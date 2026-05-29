from __future__ import annotations

import json
from dataclasses import dataclass

from openhands.app_server.file_store.files import FileStore
from openhands.app_server.secrets.secrets_models import Secrets
from openhands.app_server.secrets.secrets_store import SecretsStore
from openhands.app_server.utils.async_utils import call_sync_from_async


# PocketHands §5.3b — sanitize user_id before using it as a path segment so a
# crafted user_id can't break out of the namespacing dir.
def _sanitize_user_id(user_id: str | None) -> str | None:
    if not user_id:
        return None
    cleaned = user_id.replace("/", "_").replace("\\", "_").replace("..", "_")
    return cleaned or None


@dataclass
class FileSecretsStore(SecretsStore):
    file_store: FileStore
    path: str = 'secrets.json'

    async def load(self) -> Secrets | None:
        try:
            json_str = await call_sync_from_async(self.file_store.read, self.path)
            kwargs = json.loads(json_str)
            provider_tokens = {
                k: v
                for k, v in (kwargs.get('provider_tokens') or {}).items()
                if v.get('token')
            }
            kwargs['provider_tokens'] = provider_tokens
            secrets = Secrets(**kwargs)
            return secrets
        except FileNotFoundError:
            return None

    async def store(self, secrets: Secrets) -> None:
        json_str = secrets.model_dump_json(context={'expose_secrets': True})
        await call_sync_from_async(self.file_store.write, self.path, json_str)

    @classmethod
    async def get_instance(cls, user_id: str | None) -> FileSecretsStore:
        """Get a FileSecretsStore instance using the global config's file_store.

        PocketHands §5.3b — namespace the secrets.json path by user_id so each
        signed-in GitHub user gets their own secrets file. Without this,
        upstream's single global ``secrets.json`` would leak provider tokens
        (GitHub PATs, etc.) and custom secrets between users.
        """
        from openhands.app_server.config import get_global_config

        file_store = get_global_config().file_store
        safe_id = _sanitize_user_id(user_id)
        path = f"users/{safe_id}/secrets.json" if safe_id else "secrets.json"
        return FileSecretsStore(file_store, path=path)
