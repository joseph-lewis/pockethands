# TODO: Merge this module with openhands.app_server.config
import os

from openhands.app_server.types import AppMode, ServerConfigInterface
from openhands.app_server.utils.import_utils import get_impl
from openhands.app_server.utils.logger import openhands_logger as logger


# PocketHands §5.3 — translate the simpler OPENHANDS_AUTH_STRATEGY env (driven
# by the systemd unit / openhands-app.env) into the upstream `user_auth_class`
# attribute. Upstream supports OPENHANDS_CONFIG_CLS for the same end, but the
# deploy infra was designed around OPENHANDS_AUTH_STRATEGY=github_oauth, so we
# honor that. Unknown values fall back to the upstream default.
_AUTH_STRATEGY_TO_USER_AUTH_CLASS: dict[str, str] = {
    "default": "openhands.app_server.user_auth.default_user_auth.DefaultUserAuth",
    "github_oauth": (
        "openhands.server.auth.github_oauth_user_auth.GitHubOAuthUserAuth"
    ),
}


def _resolve_user_auth_class() -> str:
    strategy = os.environ.get("OPENHANDS_AUTH_STRATEGY", "default").strip().lower()
    resolved = _AUTH_STRATEGY_TO_USER_AUTH_CLASS.get(strategy)
    if resolved is None:
        logger.warning(
            "Unknown OPENHANDS_AUTH_STRATEGY=%r, falling back to default", strategy
        )
        resolved = _AUTH_STRATEGY_TO_USER_AUTH_CLASS["default"]
    return resolved


class ServerConfig(ServerConfigInterface):
    config_cls = os.environ.get('OPENHANDS_CONFIG_CLS', None)
    app_mode = AppMode.OPENHANDS
    posthog_client_key = 'phc_3ESMmY9SgqEAGBB6sMGK5ayYHkeUuknH2vP6FmWH9RA'
    github_client_id = os.environ.get('GITHUB_APP_CLIENT_ID', '')
    enable_billing = os.environ.get('ENABLE_BILLING', 'false') == 'true'
    hide_llm_settings = os.environ.get('HIDE_LLM_SETTINGS', 'false') == 'true'
    # This config is used to hide the microagent management page from the users for now. We will remove this once we release the new microagent management page.
    settings_store_class: str = (
        'openhands.app_server.settings.file_settings_store.FileSettingsStore'
    )
    secret_store_class: str = (
        'openhands.app_server.secrets.file_secrets_store.FileSecretsStore'
    )
    # PocketHands §5.3 — resolved from OPENHANDS_AUTH_STRATEGY at import time.
    user_auth_class: str = _resolve_user_auth_class()
    analytics_user_provider_class: str | None = None
    enable_v1: bool = os.getenv('ENABLE_V1') != '0'

    def verify_config(self):
        if self.config_cls:
            raise ValueError('Unexpected config path provided')

    def get_config(self):
        config = {
            'APP_MODE': self.app_mode,
            'GITHUB_CLIENT_ID': self.github_client_id,
            'POSTHOG_CLIENT_KEY': self.posthog_client_key,
            'FEATURE_FLAGS': {
                'ENABLE_BILLING': self.enable_billing,
                'HIDE_LLM_SETTINGS': self.hide_llm_settings,
            },
        }

        return config


def load_server_config() -> ServerConfig:
    config_cls = os.environ.get('OPENHANDS_CONFIG_CLS', None)
    logger.info(f'Using config class {config_cls}')

    server_config_cls = get_impl(ServerConfig, config_cls)
    server_config: ServerConfig = server_config_cls()
    server_config.verify_config()

    return server_config
