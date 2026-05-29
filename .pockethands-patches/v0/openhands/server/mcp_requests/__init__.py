"""Request-an-MCP subsystem (PRD §6).

A durable queue of user-submitted "please add this MCP" requests. Users
submit via `POST /api/users/me/mcp_requests`; the admin scans the queue via
`GET /api/admin/mcp_requests` and triages each row with
`PATCH /api/admin/mcp_requests/{id}`.

The storage layer here mirrors `openhands.server.billing.storage` — a single
SQLite file (path from `config.db_path()`), a per-path cached engine, and
plain CRUD helpers. The HTTP routers (PRD §6.2 — built in later tasks) sit on
top of this module.
"""
