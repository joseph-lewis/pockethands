"""mempalace_bridge — per-user MemPalace HTTP bridge.

Multiplexes one MCP stdio sub-process per user, routed by ``X-User-Id``
header. See ``./README.md`` and ``../.ralph/prd.md`` §4.2 lines 140-148.
"""

__version__ = "0.1.0"
