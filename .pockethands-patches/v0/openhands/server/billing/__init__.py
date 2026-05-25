"""User entitlements + Stripe webhook subsystem (PRD §9).

Receives Stripe webhook events, materialises subscription state into the
local `user_entitlements` table, and exposes per-user / admin lookup
routes. The community-MCP submitter gate consults this table (with an
env-var fallback) — see `openhands.server.mcp_community.config`.
"""
