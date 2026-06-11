from openhands.app_server.settings.file_settings_store import FileSettingsStore
from openhands.server.knowledge_health.router import knowledge_health_router
from openhands.server.mcp_catalog.per_user_mining import mine_user_now, should_mine_on_idle
from openhands.server.mcp_catalog.per_user_mining_loop import _enumerate_user_safe_ids
from openhands.server.push.hooks import on_agent_state_change

assert FileSettingsStore is not None
assert knowledge_health_router is not None
assert callable(mine_user_now)
assert callable(should_mine_on_idle)
assert callable(_enumerate_user_safe_ids)
assert callable(on_agent_state_change)
print('knowledge-health/mcp-install v73 smoke OK')
