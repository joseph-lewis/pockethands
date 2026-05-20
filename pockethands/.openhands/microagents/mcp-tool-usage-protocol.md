---
name: mcp-tool-usage-protocol
type: knowledge
triggers: []
agent: CodeActAgent
---

# MCP Tool Usage Protocol

## Before calling any MCP tool

Read the tool descriptor first. Never guess tool names or argument shapes. If you don't know what tools a server exposes, attempt a simple call and read the error — it lists available tools.

## Error handling — the golden rules

1. **"MCP server does not exist"**: do not retry blindly. Tell the user the server is offline. The MCP servers run as docker-compose services on the WSL host; if one is down, the user restarts it with `docker compose restart <name>` on WSL (see `pockethands/docs/MCP_PROVISIONING.md`).

2. **"Browser locked" / "not connected" / "already in use"** (Playwright): try once more. If it fails again, STOP and tell the user to restart the MCP server. Do NOT attempt to kill processes via shell.

3. **Same MCP call fails 2 times in a row**: STOP the loop immediately. Do not retry a third time. Report what happened and what the user should do.

4. **Never fix MCP infra via shell from inside the agent.** The agent does NOT have authority to restart MCP containers (Phase G of the provisioning plan adds an allowlisted RPC for this; until that ships, MCP restart is a human operation).

## Anti-patterns (never do these)

- Loop on the same failing MCP call (3+ retries)
- Guess tool names or argument names
- Try to "fix" a disconnected MCP by running shell commands
- Read terminal files to debug MCP

## Playwright-specific

Correct tool names on the `playwright` server: `browser_navigate`, `browser_click`, `browser_type`, `browser_screenshot`, `browser_snapshot`, `browser_hover`, `browser_select_option`, `browser_press_key`, `browser_scroll`, `browser_wait`, `browser_close`. NEVER `navigate` / `click` / `screenshot` (no prefix).
