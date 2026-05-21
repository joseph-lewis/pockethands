"""Per-user MCP opt-in HTTP endpoints (PRD §6.3, Phase API).

`router.py` exposes the `/api/users/me/mcp_opt_ins/...` surface that the
Flutter Global-MCPs screen (Phase FL) drives. T-AP2-API1 ships the toggle-ON
endpoint; API2/API3/API4/API5 extend the same `opt_ins_router`. T-AP2-API6
adds `admin_state_router` (`GET /api/admin/mcp_state.json`) — the read-only
admin view (PRD §6.6) that the Flutter admin section reads.
"""
