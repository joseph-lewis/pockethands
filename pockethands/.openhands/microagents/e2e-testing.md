---
name: e2e-testing
type: knowledge
triggers: ["test", "qa", "e2e", "playwright", "marionette"]
agent: CodeActAgent
---

# E2E Testing — Playwright (web) + Marionette (Flutter native)

When the user asks for testing, QA, E2E, debugging, or "test my app/site", perform a **full QA sweep**:

1. **Navigation & structure**: visit every reachable page/screen, test all nav links, verify back navigation, check deep links.
2. **Interactive elements**: click/tap every button, link, dropdown; verify each produces the expected result.
3. **Forms & input**: test all text fields, dropdowns, pickers, toggles; test validation (empty submit, invalid data, edge cases).
4. **Visual & rendering**: screenshots at each major screen; flag overflow / clipping / misalignment.
5. **Error & edge cases**: no-network, permission dialogs, empty states, loading states.
6. **Accessibility**: semantic labels, focus order.

**Tools by target**:
- Any website / web app → `playwright` MCP (`browser_navigate`, `browser_click`, `browser_type`, `browser_screenshot`, `browser_snapshot`)
- Flutter native (PocketHands app on simulator/device) → `marionette` MCP (`connect`, `getScreenDescription`, `tap`, `enterText`, `scroll`, `takeScreenshot`)

**Screenshots**: save real PNG files to `pockethands/docs/test-reports/screenshots/[YYYY-MM-DD]-[screen]-[n].png`. Embed in the markdown report with relative paths.

**Report**: `pockethands/docs/test-reports/[date]-[app-name]-e2e-report.md`. Build the report INCREMENTALLY as you go — don't wait until the end. Header, then issues as you find them, then summary at close.

**READ-ONLY mode**: testing is investigation, not implementation. Don't edit source code, don't modify DB records, don't run migrations. Add fixes as detailed recommendations in the report (with file paths + suggested code). DO NOT use DBMCP to bypass the UI — all test interactions go through the actual UI.

**No artificial delays**: never `sleep` between actions; chain as fast as possible. Only acceptable wait is for an actual page transition.
