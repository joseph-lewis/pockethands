"""Environment-driven config for the FCM push subsystem.

PRD: `.ralph/prd.md` §2.4 (FCM credentials) + §3 (file layout).

Two env vars own the contract:

- ``FIREBASE_SERVICE_ACCOUNT_JSON_PATH`` — absolute path to the Firebase
  service-account JSON on the WSL host. When unset or pointing at a missing
  file we degrade to "FCM not configured" (the dispatcher logs ONE warning
  per process start and no-ops — see §2.4 / T-FCM-S14). Validation is a hard
  error only when the env var IS set AND the operator asks for the parsed
  credentials via :func:`load_service_account` / :func:`get_push_config`.
- ``POCKETHANDS_FCM_DB_PATH`` — path to the SQLite file the device-token
  store lives in. Defaults to ``~/.openhands/push.db`` to match
  ``models.DEFAULT_DB_PATH``.

The required keys on the service-account JSON come from Google's documented
schema for a service-account credential: ``project_id``, ``private_key``,
``client_email``. We validate just those three because they are the only
fields the OAuth2 minting path in ``fcm_client.py`` (T-FCM-S5) reads.
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping, Optional

from .models import DEFAULT_DB_PATH


FIREBASE_SERVICE_ACCOUNT_JSON_PATH_ENV = "FIREBASE_SERVICE_ACCOUNT_JSON_PATH"
POCKETHANDS_FCM_DB_PATH_ENV = "POCKETHANDS_FCM_DB_PATH"

REQUIRED_SERVICE_ACCOUNT_KEYS: tuple[str, ...] = (
    "project_id",
    "private_key",
    "client_email",
)


class ServiceAccountConfigError(ValueError):
    """Raised when a present service-account JSON fails validation.

    A *missing* env var is NOT an error (see :func:`get_push_config`); it
    only signals "FCM disabled". This exception is reserved for the case
    where the operator explicitly pointed us at a file that is unreadable,
    not valid JSON, not an object, or missing one of
    :data:`REQUIRED_SERVICE_ACCOUNT_KEYS`.
    """


@dataclass(frozen=True)
class PushConfig:
    """Resolved push subsystem configuration.

    ``service_account`` is ``None`` when the env var is unset — that maps
    to the "FCM not configured, dispatcher is a no-op" mode required by
    PRD §2.4. ``db_path`` is always populated (the token registry endpoint
    is useful even when sends are disabled).
    """

    db_path: Path
    service_account_path: Optional[Path]
    service_account: Optional[Mapping[str, str]]

    @property
    def fcm_enabled(self) -> bool:
        return self.service_account is not None


def _resolve_db_path(db_path: Optional[str] = None) -> Path:
    raw = db_path or os.environ.get(POCKETHANDS_FCM_DB_PATH_ENV) or DEFAULT_DB_PATH
    return Path(raw).expanduser().resolve()


def _resolve_service_account_path(path: Optional[str] = None) -> Optional[Path]:
    raw = path if path is not None else os.environ.get(FIREBASE_SERVICE_ACCOUNT_JSON_PATH_ENV)
    if not raw:
        return None
    return Path(raw).expanduser().resolve()


def load_service_account(path: Path) -> Mapping[str, str]:
    """Read + validate a Firebase service-account JSON.

    Raises :class:`ServiceAccountConfigError` when the file is missing,
    unreadable, not valid JSON, not an object, or missing any of
    :data:`REQUIRED_SERVICE_ACCOUNT_KEYS`. Returns the parsed mapping on
    success.
    """
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError as exc:
        raise ServiceAccountConfigError(
            f"FIREBASE_SERVICE_ACCOUNT_JSON_PATH points at a missing file: {path}"
        ) from exc
    except OSError as exc:
        raise ServiceAccountConfigError(
            f"Cannot read Firebase service-account JSON at {path}: {exc}"
        ) from exc

    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ServiceAccountConfigError(
            f"Firebase service-account JSON at {path} is not valid JSON: {exc.msg}"
        ) from exc

    if not isinstance(parsed, dict):
        raise ServiceAccountConfigError(
            f"Firebase service-account JSON at {path} must be a JSON object, "
            f"got {type(parsed).__name__}"
        )

    missing = [k for k in REQUIRED_SERVICE_ACCOUNT_KEYS if not parsed.get(k)]
    if missing:
        raise ServiceAccountConfigError(
            f"Firebase service-account JSON at {path} is missing required "
            f"keys: {', '.join(missing)}"
        )

    return parsed


def get_push_config(
    *,
    db_path: Optional[str] = None,
    service_account_path: Optional[str] = None,
) -> PushConfig:
    """Build a :class:`PushConfig` from env / explicit overrides.

    Pass-through args take precedence over env vars so tests don't have to
    monkey-patch ``os.environ``. A missing service-account env var yields
    ``service_account=None`` (no exception) — that's the documented
    "FCM disabled" path. A present-but-broken file raises
    :class:`ServiceAccountConfigError` so the operator hears about it loudly
    at startup; the dispatcher catches that and degrades to a warn-once
    no-op (T-FCM-S14).
    """
    resolved_db = _resolve_db_path(db_path)
    resolved_sa_path = _resolve_service_account_path(service_account_path)
    sa: Optional[Mapping[str, str]] = None
    if resolved_sa_path is not None:
        sa = load_service_account(resolved_sa_path)
    return PushConfig(
        db_path=resolved_db,
        service_account_path=resolved_sa_path,
        service_account=sa,
    )


__all__ = [
    "FIREBASE_SERVICE_ACCOUNT_JSON_PATH_ENV",
    "POCKETHANDS_FCM_DB_PATH_ENV",
    "REQUIRED_SERVICE_ACCOUNT_KEYS",
    "PushConfig",
    "ServiceAccountConfigError",
    "get_push_config",
    "load_service_account",
]
