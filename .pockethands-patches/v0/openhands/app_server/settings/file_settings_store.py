from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass

from openhands.app_server.file_store.files import FileStore
from openhands.app_server.settings.settings_models import Settings
from openhands.app_server.settings.settings_store import SettingsStore
from openhands.app_server.utils.async_utils import call_sync_from_async

logger = logging.getLogger(__name__)


# PocketHands §5.3b — VALIDATE but DO NOT TRANSFORM user_id for path construction.
#
# CRITICAL FIX for D3.2 (install→refresh persistence gap):
# The production nested layout uses the RAW colon-form ID as the directory name
# (e.g. `users/github:224364721/settings.json`). The opt-in router's
# `_resolve_user_settings_path` resolves to this exact file. Therefore,
# FileSettingsStore must also construct paths using the RAW ID, NOT a transformed
# version (the old behavior replaced `/` with `_`, causing a path mismatch).
#
# Security: validate that the ID is safe for use as a path segment. Reject
# dangerous characters that could enable path traversal. Accept GitHub OAuth IDs
# (`github:\d+`) and simple alphanumeric names.
#
# Validation rules:
# - Must not be empty
# - Must not contain path separators (`/`, `\`, `..`)
# - Must not contain shell-escapable characters (`;`, `&`, `|`, `$`, backtick)
# - Must be printable ASCII
def _sanitize_user_id(user_id: str | None) -> str | None:
    if not user_id:
        return None

    # Reject path traversal and dangerous shell characters
    if any(char in user_id for char in ('/', '\\', '..', '\x00', ';', '&', '|', '$', '`')):
        return None

    # Ensure the ID is safe for use as a directory/file name
    # Allow: alphanumerics, colon (GitHub IDs), underscore, hyphen
    for char in user_id:
        if not (char.isalnum() or char in ('-', '_', ':')):
            return None

    # Return the validated ID as-is (NO transformation)
    return user_id


def _opt_in_safe_id(user_id: str) -> str:
    """Mirror mcp_opt_ins.router._sanitize_user_safe_id for flat fallback paths."""
    return re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]


def _settings_paths_for_user(user_id: str) -> list[str]:
    """Candidate settings paths in the same order the opt-in router uses.

    Production resolves to the nested raw-id file. Legacy tests / older installs
    may still have a flat opt-in-safe file, and very old settings stores used a
    colon-to-underscore file. `load()` probes these in order, while `store()`
    writes to the already-resolved `self.path` so a loaded legacy file is not
    silently forked.
    """
    paths = [f"users/{user_id}/settings.json"]
    opt_in_safe = _opt_in_safe_id(user_id)
    if opt_in_safe and opt_in_safe != user_id:
        paths.append(f"users/{opt_in_safe}.json")
    underscore_safe = user_id.replace(':', '_')
    if underscore_safe != user_id and underscore_safe != opt_in_safe:
        paths.append(f"users/{underscore_safe}.json")
    return paths


async def _resolve_existing_settings_path(file_store: FileStore, user_id: str) -> str:
    """Return the existing settings path for user_id, or the canonical nested path."""
    candidates = _settings_paths_for_user(user_id)
    for candidate in candidates:
        try:
            await call_sync_from_async(file_store.read, candidate)
            return candidate
        except FileNotFoundError:
            continue
    return candidates[0]


@dataclass
class FileSettingsStore(SettingsStore):
    file_store: FileStore
    path: str = 'settings.json'
    # PocketHands §5.2 — the RAW canonical user id (e.g. ``github:42229769``),
    # or None for anonymous/single-user (default-auth) deploys. Set by
    # ``get_instance``. Passed verbatim to the opt-in subsystem's seeder, which
    # applies its OWN sanitiser (`github:<id>` → `github-<id>`) so the seeded
    # opt-ins land in the SAME per-user opt-in store the toggle API writes —
    # NOT this settings.json (the two subsystems use separate files by design).
    raw_user_id: str | None = None

    async def load(self) -> Settings | None:
        try:
            json_str = await call_sync_from_async(self.file_store.read, self.path)
            kwargs = json.loads(json_str)
            # Seed a Default profile from legacy agent_settings.llm when
            # llm_profiles is absent — pre-llm_profiles settings.json files
            # would otherwise present an empty profiles UI on upgrade.
            if 'llm_profiles' not in kwargs:
                legacy_llm = (kwargs.get('agent_settings') or {}).get('llm')
                if isinstance(legacy_llm, dict) and legacy_llm.get('model'):
                    kwargs['llm_profiles'] = {
                        'profiles': {'Default': legacy_llm},
                        'active': 'Default',
                    }
            settings = Settings(**kwargs)

            # Turn on V1 in OpenHands
            # We can simplify / remove this as part of V0 removal
            settings.v1_enabled = True

            return settings
        except FileNotFoundError:
            return None

    async def store(self, settings: Settings) -> None:
        json_str = settings.model_dump_json(
            context={'expose_secrets': True, 'persist_settings': True}
        )

        # PocketHands §5.2 — detect whether this is the FIRST write of this
        # user's settings file (i.e. first sign-in). We probe existence BEFORE
        # writing; `load()` returns None only on FileNotFoundError, so a None
        # here means "no settings file yet → first creation". Anonymous /
        # single-user deploys (user_safe_id is None) are never seeded.
        is_first_creation = False
        if self.raw_user_id:
            try:
                await call_sync_from_async(self.file_store.read, self.path)
            except FileNotFoundError:
                is_first_creation = True
            except Exception:  # noqa: BLE001 — probe must never block the write
                is_first_creation = False

        await call_sync_from_async(self.file_store.write, self.path, json_str)

        # PocketHands §5.2 — seed default MCP opt-ins once, on first sign-in.
        # The seeder applies the opt-in subsystem's own sanitiser to raw_user_id
        # and writes into that subsystem's per-user store (the toggle-API file),
        # which is intentionally separate from this settings.json. Best-effort:
        # a seeding hiccup must NEVER break sign-in / settings save.
        if is_first_creation and self.raw_user_id:
            try:
                from openhands.server.mcp_opt_ins.default_seed import (
                    seed_default_opt_ins_for_user,
                )

                summary = await call_sync_from_async(
                    seed_default_opt_ins_for_user, self.raw_user_id
                )
                logger.info(
                    'first-signin MCP seeding: user=%s summary=%s',
                    self.raw_user_id, summary,
                )
            except Exception as exc:  # noqa: BLE001 — never break sign-in
                logger.warning(
                    'first-signin MCP seeding failed for user=%s (%s: %s) — '
                    'continuing; user can opt in manually',
                    self.raw_user_id, type(exc).__name__, exc,
                )

    @classmethod
    async def get_instance(cls, user_id: str | None) -> FileSettingsStore:
        """Get a FileSettingsStore instance using the global config's file_store.

        PocketHands §5.3b — namespace the settings.json path by user_id so each
        signed-in GitHub user gets their own file. Without this, upstream's
        single global ``settings.json`` would leak LLM profiles + API keys
        between users. ``user_id`` is the canonical ``github:<numeric_id>``
        produced by ``GitHubOAuthUserAuth.get_user_id()``; for anonymous
        (default-auth, single-user) deploys ``user_id`` is ``None`` and we
        fall back to the upstream path.
        """
        from openhands.app_server.config import get_global_config

        file_store = get_global_config().file_store
        safe_id = _sanitize_user_id(user_id)
        path = (
            await _resolve_existing_settings_path(file_store, safe_id)
            if safe_id else "settings.json"
        )
        # raw_user_id (NOT safe_id): the opt-in seeder applies its own sanitiser.
        return FileSettingsStore(file_store, path=path, raw_user_id=user_id)
