"""sentinel_proxy — per-user Sentinel prefix proxy.

A stateless FastAPI shim that fronts the ONE shared ``oh-mcp-sentinel``
container. Rewrites project-identifying arguments to add a
``${user_safe_id}/`` prefix on the way IN, and demangles that prefix on the
way OUT. See ``./README.md`` and ``../.ralph/prd.md`` §4.3 lines 152-156.
"""

__version__ = "0.1.0"
