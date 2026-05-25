"""Runtime tool wrappers for the PocketHands OpenHands overlay.

Currently hosts `ralph` — the eleven MCP tool wrappers (PRD §8.2) the
OpenHands runtime agent calls when a Ralph microagent (PRD §8.1) routes a
`/ralph*` command. Each tool is a thin async wrapper over the corresponding
`/api/v1/ralph/...` REST endpoint (`openhands.server.routes.ralph`, T-RP-J6).
"""
