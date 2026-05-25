# PocketHands — Full E2E QA Sweep on Android Emulator

> **Mode:** Ralph-driven QA pass. Read-only on the user-facing product
> (no destructive server state changes, no test fixtures left behind on
> the OpenHands server). Source-code edits are PERMITTED **only** when
> a mobile-layout / visual-polish improvement is required to make a
> screen "look good on mobile" (see §6 — "Allowed source edits").
>
> **Owner / contact context:** the human (Joseph) has authorised use of
> his GitHub login `joseph.evan.lewis@gmail.com` (password is in
> `~/.config/openhandapp/github_test_password`, chmod 600 — see §2.4).
> Do NOT echo the password to a shell. Do NOT commit it. Do NOT push
> it to MemPalace / Obsidian / Sentinel context.
>
> **Run host:** WSL Ubuntu 24.04 on the Windows dev box. Emulator runs
> on the Windows host. ADB bridge into WSL is set up (see
> `.ralph/docs/wsl-adb-setup.md`). Marionette MCP is registered in WSL
> claude (`marionette: /home/claude/.pub-cache/bin/marionette_mcp`).
> Flutter debug session driven by `pockethands/scripts/run_flutter_debug.sh`.

---

## §1 — Goal

Drive the PocketHands Flutter app on the Windows-host Android emulator
end-to-end as the real user `joseph-lewis` and produce a structured
QA report covering every reachable screen, every interactive element,
and every supporting feature. Specifically:

1. **Sign in** with the user's GitHub identity (OAuth flow, real
   `joseph.evan.lewis@gmail.com`).
2. **Navigate** every screen the app exposes (see §4 for the full
   tree) and confirm each is reachable, renders without overflow /
   clipping / dead buttons, and is usable on a phone-sized viewport.
3. **Exercise every interactive element** on every screen — buttons,
   tabs, text fields, dropdowns, switches, pull-to-refresh, app-bar
   actions, overflow menus, FABs, sheets, dialogs. Flag dead buttons
   and misleading-but-static elements.
4. **Verify git project listing + detail** works — the user's GitHub
   repos are listed via the OpenHands `/api/v1/git/repositories`
   surface, detail loads, and starting a conversation against a repo
   reaches the chat screen.
5. **Verify MCP tooling works inside the app** — Settings → MCP
   Catalog renders the server-managed fleet, Settings → MCP (Global)
   lists user-scoped servers, Settings → Knowledge Health surfaces
   Obsidian / MemPalace reachability, Settings → Agent Config Sync
   runs an import without error.
6. **Run a smoke conversation end-to-end** — create a new conversation
   against the user's `joseph-lewis/OpenHandApp` repo, send a SAFE
   read-only prompt (see §2.3), confirm a response arrives, confirm
   the chat UI handles in-flight events / stream-events / status
   pills correctly.
7. **Catalogue layout / polish issues** screen-by-screen against a
   mid-size phone viewport (the emulator AVD's native viewport — do
   not resize). Where a fix is small and harmless (see §6) apply it
   in-place and commit; where it is risky or scope-creeping, file it
   in the report as a recommendation only.
8. **Produce a final report** at `docs/test-reports/<DATE>-pockethands-e2e-report.md`
   with embedded screenshots saved next to it (see §7).

---

## §2 — Environment + credentials + safety

### §2.1 — Preconditions to verify before any test action

Run these in the order below. If any fails, fix that layer first; do
not proceed past it.

```bash
# WSL claude (NOT Mac). Run from WSL via the AGENTS.md sshpass cmd.
claude mcp list | grep -E '^marionette'    # ✓ Connected
adb devices                                 # emulator-5554  device
adb shell getprop sys.boot_completed        # 1
test -s /tmp/marionette_vm_uri.txt && cat /tmp/marionette_vm_uri.txt
```

If `/tmp/marionette_vm_uri.txt` is empty/missing → bounce
`pockethands/scripts/run_flutter_debug.sh` and wait for the URI line.

### §2.2 — GitHub login (real user)

The OAuth flow on the emulator hands the WebView (Chrome custom tab)
control during sign-in. Use Joseph's credentials ONLY for the sign-in
step; do not log into any other site, do not touch other GitHub repos,
do not change account settings.

**Credentials live at:**

```
WSL: /home/claude/.config/openhandapp/github_test_password   (chmod 600)
```

If the file is missing the human will paste it into chat — do NOT echo
the password to a shell; pipe it into the OAuth form via the
keystroke-injection path documented in
`.ralph/docs/marionette-e2e-runbook.md` §4 (we synthesize touch +
text-input events via the marionette MCP, never echo).

Email: `joseph.evan.lewis@gmail.com`

### §2.3 — SAFE prompt for the smoke conversation

The smoke prompt must be **strictly read-only** on the server side. Use
exactly:

> "List the top-level files in this repo, no edits. Reply with just the file names."

Do NOT prompt anything that:
- modifies repo content,
- pushes commits,
- runs MCP tools that mutate external state,
- triggers any `gh` write command,
- starts long-running tasks (no `npm install`, no `flutter build`).

### §2.4 — Hard "do not touch" list

- **Do NOT** push commits to any repo other than `OpenHandApp` itself
  (and only for §6 mobile-polish edits we explicitly committed).
- **Do NOT** modify the OpenHands server, its containers, its env
  files, its MCP catalog YAMLs, or the user's per-user namespace on
  the server.
- **Do NOT** change any of the user's saved settings on the OpenHands
  server (LLM profile, rules, MCP config, system prompt). Read-only
  inspection only.
- **Do NOT** sign Joseph out of GitHub on his behalf when the run ends
  — leave the OAuth session intact.
- **Do NOT** alter `.ralph/queue.json` by hand (per AGENTS.md hard
  rule 6).
- **Do NOT** call `OPENHANDS_ALLOWED_GITHUB_LOGINS` write paths.
- **Do NOT** include the password in journal entries, evidence files,
  reports, MemPalace drawers, Sentinel context, or any committed file.

### §2.5 — Failure ceiling

If marionette / the emulator / Flutter debug session fails 2x in a row
on the SAME operation, STOP — do not loop. Capture diagnostics
(`oh_mcp_status`, `journalctl_tail`, `docker_ps`, the failing logs)
into `.ralph/iterations/<iter>/e2e-blocker.md` and surface the blocker
in the tracker as a `human-needed` row. Continue with any other
testable screens that don't depend on the blocked operation.

---

## §3 — Tooling

### §3.1 — Marionette MCP (Flutter native)

Use the Marionette tool family in WSL claude:

- `connect(vmServiceUri=<contents of /tmp/marionette_vm_uri.txt>)`
- `getScreenDescription()` — widget tree of the current screen
- `tap(selector="<widget key>")` — synthetic touch by Key()
- `enterText(selector=..., text=...)` — type into a TextField
- `scroll(direction=up|down, pixels=N)` — scroll the focused scrollable
- `pressBack()` — Android back button
- `takeScreenshot(outputPath=...)` — write a PNG to disk

Selectors are widget `Key()` values from
`pockethands/lib/...`. When a screen lacks a key on an element you
need to interact with, use a `byText("...")` selector as fallback; if
that also fails, file the missing-key as a §6-eligible polish edit
(adding a stable `Key('<screen>-<element>')` is harmless).

### §3.2 — Other MCPs touched

- **Sentinel** — Call `sentinel_review` once per iter at iter end
  with the full git diff + this PRD as `taskPrompt` + the screenshots
  listed in `mcpToolSummaries`. Auto-mode picks strictness.
- **DBMCP / Supabase / Vercel** — NOT used in this PRD.
- **Obsidian / MemPalace** — search-only at iter start (look for prior
  notes about UI bugs on this app); writes ONLY at the very end, ONE
  AI-Capture summarising findings, no per-finding spam.

---

## §4 — Screen tree to cover

Walk these in order. Mark each with one of ✅ Pass / ⚠️ Warning /
❌ Fail and capture a screenshot. The route paths come from
`pockethands/lib/app.dart`.

1. **Onboarding wizard** (`/onboarding`)
   - Step 1: Welcome — `WelcomeStep` — verify copy renders, button advances.
   - Step 2: Server URL — `ServerUrlStep` — default value, validation
     on bad URL, "Test connection" path.
   - Step 3: GitHub sign-in — `GithubSignInStep` — **do the real OAuth**
     with Joseph's credentials. Verify success returns the user to the
     wizard with their GitHub avatar/username visible.
   - Step 4: Default model — `DefaultModelStep` — list renders, pick
     succeeds, "Finish" lands on Home.
   - First-sign-in banner — `FirstSignInBanner` — appears after step 4
     if applicable.

2. **Home** (`/`) — `HomeScreen`
   - All home tiles render, tap each, confirm navigation.
   - App-bar actions + overflow menu (settings entry-points).
   - Pull-to-refresh / scroll behaviour.

3. **Project list** (`/projects` or whatever `ProjectListScreen.routePath` is)
   - User's GitHub repos load. **Confirm `joseph-lewis/OpenHandApp` appears.**
   - Search/filter (if present).
   - Tap a repo → detail loads.

4. **Project detail** (`/projects/detail?repo=joseph-lewis/OpenHandApp`)
   - Repo metadata renders.
   - "Start a conversation" / new-chat affordance works.
   - Existing app-conversations (if any) list correctly.

5. **New chat** (`/new-chat?repo=joseph-lewis/OpenHandApp`)
   - Prompt text field accepts input.
   - Send goes to chat screen with a conversation id.

6. **Chat screen** (`/conversations/:id`)
   - Smoke-prompt round-trip (§2.3 prompt).
   - Message bubble layout (user vs agent), status pill, event stream,
     auto-scroll, mic button (don't grant mic perms — just verify the
     button is present + tappable).
   - File-upload affordance present + opens picker (cancel the picker,
     don't actually upload).
   - Overflow menu → "View rules" routes to RulesProjectScreen.

7. **Active runs** (`ActiveRunsScreen.routePath`)
   - List renders even when empty (empty state).
   - Tap an active run (if any) → it routes correctly.

8. **Settings hub** (entry-points from HomeScreen overflow menu OR a
   "Settings" tile — verify either path)
   - Sub-screens (each via §4.9–§4.16 below).

9. **Settings → LLM Profiles** (`/settings/profiles`)
   - List renders, select-default works (do NOT change the default —
     just verify the radio/check responds visually then back out).

10. **Settings → System Prompt** (`/settings/system-prompt`)
    - Text loads from server, editor is scrollable, "Save" button
      reachable but **do not press save** — back out instead.

11. **Settings → Rules — Global** (`/settings/rules`)
    - List of global rules renders.
    - Open one rule → renders.
    - Back to list.

12. **Settings → Rules — Project (read-only)** (reached from chat overflow)
    - Project-scoped rules render for the conversation.

13. **Settings → MCP — Global** (`/settings/mcp`)
    - Per-user MCP servers list renders, "Add server" sheet opens then
      closes without saving.

14. **Settings → MCP Catalog** (`/settings/mcp-catalog`)
    - Server-managed fleet renders. "Reload catalog" button visible
      but **do not press** (it's idempotent but generates server log
      noise; recommend only if no recent reload showing).

15. **Settings → Server / Appearance** (`/settings/server`)
    - Theme toggle (System / Light / Dark) — flip Light, screenshot,
      flip back to original.
    - Base URL row visible.
    - About info visible.

16. **Settings → Agent Config Sync** (`/settings/agent-config-sync`)
    - Screen renders + the "Import" button is visible. Tap the button
      and let the import run — it's read-only on disk; just verifies
      the endpoint returns 200. Screenshot success state.

17. **Settings → Knowledge Health** (`/settings/knowledge-health`)
    - Obsidian + MemPalace reachability + freshness tiles render.
    - Stale states show their warning copy. Screenshot whatever state
      it's in today.

18. **Share Intake** (`ShareIntakeScreen.routePath`)
    - Not exercisable from inside the app (only from a SEND intent on
      the OS). Document as "not exercised in this pass" — do NOT try
      to mock a SEND intent.

---

## §5 — Element-level checklist per screen

For each screen above:

1. **Snapshot before**: `getScreenDescription()` + `takeScreenshot`.
2. **Enumerate every interactive widget** the description returns.
3. **Tap each** in turn. After each tap:
   - Re-snapshot.
   - If a route changed → screenshot the new route, finish testing
     there, then `pressBack()` to return.
   - If a dialog/sheet opened → screenshot the dialog, dismiss it
     without confirming any destructive action.
   - If nothing happened → flag as a "dead button" in the report.
4. **Form fields**:
   - Empty submit (verify validation error renders or button is
     disabled).
   - One valid input (verify it accepts).
   - Discard / back out — do NOT actually save.
5. **Scrolling**:
   - Scroll the primary scrollable to the bottom — does it overflow?
     does the FAB occlude content? does the bottom inset respect the
     safe area?
6. **Theme**:
   - Verify each screen looks good in both Light and Dark (use
     §4.15 to flip once, re-walk a sample of screens — Home, Project
     list, Chat, one Settings screen — in the other theme, then flip
     back).

---

## §6 — Allowed source edits ("mobile-polish only")

You MAY edit Flutter source files when ALL of these are true:

- The change is a layout / visual fix (overflow, clipping, missing
  safe-area inset, dead button needing a no-op handler removed,
  missing `Key()` you need for testing, missing semantic label,
  contrast tweak, padding fix, broken `Hero`, etc.).
- The change is local to a single screen (no shared widget refactor,
  no provider rewiring, no API change).
- The change has zero risk of regressing logic (UI-only).
- The change does NOT touch server-side files (per AGENTS.md hard rule 1).
- The change passes `flutter analyze` and `flutter test` cleanly.

If a fix would violate any of the above → **report only**, don't fix.

When you do edit, commit each fix as its own commit with message:

```
ui(mobile-polish): <screen-name> — <one-line description>

Found during E2E QA sweep (docs/POCKETHANDS_E2E_QA_SWEEP.md).
```

---

## §7 — Final report

Write `docs/test-reports/<YYYY-MM-DD>-pockethands-e2e-report.md`
following the structure in the user's `e2e-testing` rule (Summary,
Critical 🔴, Warnings 🟡, Info 🔵, Screens Tested table,
Recommendations). Save all screenshots into
`docs/test-reports/screenshots/` next to the report, naming them
`<YYYY-MM-DD>-<screen>-<n>.png`. Reference them via relative paths in
the report.

**Build the report incrementally** — append findings + screenshots as
you go; do not wait until the end.

---

## §8 — Tracker (success criteria)

This PRD is "done" when:

- [ ] Preconditions (§2.1) all ✓ at start.
- [ ] OAuth sign-in with `joseph.evan.lewis@gmail.com` succeeds; the
      app shows Joseph's GitHub avatar / username on Home.
- [ ] All 18 screens in §4 visited; each has a screenshot saved.
- [ ] Every interactive element on each screen has been tapped (or
      explicitly skipped with a logged reason).
- [ ] Smoke conversation (§2.3) sends + receives at least one reply.
- [ ] `joseph-lewis/OpenHandApp` appears in the project list.
- [ ] MCP Catalog / Global / Knowledge Health screens render without
      error.
- [ ] Theme toggle (Light ↔ Dark) exercised on at least 4 screens.
- [ ] All mobile-polish edits (§6) committed individually with the
      required commit-message prefix.
- [ ] Final report at `docs/test-reports/<DATE>-pockethands-e2e-report.md`
      with embedded screenshots is committed.
- [ ] One Obsidian AI-Capture written at
      `Inbox/AI-Captures/openhandapp-e2e-<DATE>.md` summarising the
      pass (title, total findings, critical bugs, polish fixes
      applied, follow-ups).
- [ ] Sentinel review of the final diff returns terminal with
      `silentSuccess: true` OR all findings either dismissed (with a
      written `reason`) or addressed.

---

## §9 — Notes for the runner

- The emulator's native viewport is the mid-size phone form-factor
  (`Medium_Phone_API_35`). Do NOT resize — that's the target.
- Marionette tap timing: no artificial sleeps. The `wait` only when
  a real navigation is in flight (use `getScreenDescription` until
  the expected key appears, max 5 attempts, then bail).
- If a screen depends on the OpenHands server being healthy and the
  server is unhealthy: capture `oh_mcp_status` + `journalctl_tail`
  into the iter's evidence dir, skip that screen, continue. Do NOT
  attempt to fix the server.
- If the chat screen's mic button asks for permission: deny it, just
  verify the button is reachable.
- All evidence (screenshots, screen descriptions, transcripts) goes
  under `.ralph/iterations/<iter-id>/e2e-evidence/`. The final
  human-facing report lives at `docs/test-reports/...`.
