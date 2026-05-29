---
name: mcp-playwright
type: knowledge
triggers: ["playwright", "browser", "web test", "e2e", "screenshot"]
agent: CodeActAgent
---

# Playwright — Web E2E Testing (bundled MCP rule)

This rule ships with the `playwright` global MCP. It is attached automatically
when you opt into Playwright and removed when you opt out, so it is only present
while the `playwright` tools are actually available to you.

Use the `playwright` MCP for any website or web app the user asks you to test,
QA, screenshot, or drive.

## Correct tool names

The tools on the `playwright` server are PREFIXED: `browser_navigate`,
`browser_click`, `browser_type`, `browser_screenshot`, `browser_snapshot`,
`browser_hover`, `browser_select_option`, `browser_press_key`, `browser_scroll`,
`browser_wait`, `browser_close`. NEVER call bare `navigate` / `click` /
`screenshot` — those do not exist.

## Full QA sweep

When asked for testing/QA/E2E, cover: navigation & structure (every page, nav
links, back navigation, deep links); interactive elements (click every button,
link, dropdown); forms & input (validation, empty submit, edge cases); visual
rendering (screenshots, flag overflow/clipping); error & edge cases (no-network,
empty/loading states); accessibility (labels, focus order).

## Reporting & discipline

- Save screenshots as real PNG files under
  `pockethands/docs/test-reports/screenshots/<YYYY-MM-DD>-<screen>-<n>.png` and
  embed them in the report with relative paths.
- Write the report to `pockethands/docs/test-reports/<date>-<app>-e2e-report.md`,
  building it INCREMENTALLY as you go.
- READ-ONLY: testing is investigation, not implementation. Don't edit source;
  record fixes as recommendations with file paths.
- No artificial `sleep` between actions — only wait for real page transitions.

## Error handling

If a Playwright call reports "browser locked" / "not connected" / "already in
use", retry ONCE. If it fails again, STOP and tell the user to restart the MCP
server. Never kill processes via shell to "fix" the MCP.
