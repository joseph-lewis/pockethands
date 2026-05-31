"""Runtime tool wrappers for the PocketHands OpenHands overlay.

Hosts:
- `ralph` — the eleven MCP tool wrappers (PRD §8.2) the OpenHands runtime agent
  calls when a Ralph microagent (PRD §8.1) routes a `/ralph*` command. Each tool
  is a thin async wrapper over the corresponding `/api/v1/ralph/...` REST
  endpoint (`openhands.server.routes.ralph`, T-RP-J6).
- `ask_user_question` — the Phase 2 clarifying-question tool (PRD §2/§4): builds
  a `pockethands.question.v1` round and pauses the turn awaiting the answer
  round, delegating emit/await to a pluggable channel wired by the runtime.
"""
