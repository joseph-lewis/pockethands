---
name: mcp-marionette
type: knowledge
triggers: ["marionette", "flutter test", "native app", "emulator", "e2e"]
agent: CodeActAgent
---

# Marionette — Flutter Native Testing (bundled MCP rule)

This rule ships with the `marionette` global MCP. It is attached automatically
when you opt into Marionette and removed when you opt out, so it is only present
while the `marionette` tools are actually available to you.

Use the `marionette` MCP to drive the PocketHands Flutter app on the per-user
Android emulator (one dedicated AVD per opt-in user) for native E2E testing.

## Core tools

`connect`, `getScreenDescription`, `tap`, `enterText`, `scroll`,
`takeScreenshot`. Read a tool descriptor before calling it — never guess argument
shapes.

## Full QA sweep

When asked for native testing/QA/E2E, cover: navigation & structure (every
screen, nav, back, deep links); interactive elements (tap every button, dropdown,
picker, toggle); forms & input (validation, empty submit, edge cases); visual
rendering (`takeScreenshot` at each major screen, flag overflow/clipping); error
& edge cases (no-network, permission dialogs, empty/loading states);
accessibility (semantic labels, focus order).

## Reporting & discipline

- Save screenshots as real PNG files under
  `pockethands/docs/test-reports/screenshots/<YYYY-MM-DD>-<screen>-<n>.png` and
  embed them in the report with relative paths.
- Write the report to `pockethands/docs/test-reports/<date>-<app>-e2e-report.md`,
  building it INCREMENTALLY as you go.
- READ-ONLY: testing is investigation, not implementation. Don't edit source or
  mutate app/DB state — record fixes as recommendations with file paths.
- No artificial `sleep` between actions — only wait for a real screen transition.

## Error handling

If the same Marionette call fails twice in a row, STOP — do not retry a third
time. Report what happened and what the user should do. Never restart MCP
containers via shell from inside the agent.
