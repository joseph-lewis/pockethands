# Push-reached AppBar back-button audit — T-NV-M3

> **Task:** T-NV-M3 (PocketHands NAV_OVERHAUL, PRD §4 Phase 2).
> **Produced:** 2026-05-27 (Ralph iter-006).
> **Purpose:** For every screen reached via `push`/`pushNamed`, verify the
> AppBar relies on the default `automaticallyImplyLeading: true` and that no
> override forces the back arrow off. Decide where (if anywhere) an explicit
> `BackButton()` in `leading:` is *helpful for accessibility tooltips*.
> **Outcome:** All in-scope push-reached screens are clean — **no production
> code change required.** A regression test was added for the screen T-NV-M2
> touched (`LinkedProvidersScreen`).

## Method

```
cd pockethands
# 1. Any AppBar that disables the implicit leading anywhere under features?
grep -rn "automaticallyImplyLeading" lib/features/      # → ZERO hits
# 2. Every AppBar( definition under settings + every leading: usage
grep -rn "AppBar(" lib/features/settings/
grep -rn "leading:"  lib/features/
# 3. Read each multi-line AppBar block to confirm leading: is not overridden
```

## Findings

### Key signal: no `automaticallyImplyLeading` override exists

`grep -rn "automaticallyImplyLeading" lib/features/` returns **zero hits**.
No screen anywhere under `lib/features/` disables the implicit leading. So for
every screen reached via `push`, `canPop()` is `true` and Flutter's `AppBar`
renders the platform-correct back button automatically:

- The icon is platform-correct out of the box (`BackButtonIcon` →
  `Icons.arrow_back` on Android, `Icons.arrow_back_ios_new` on iOS) — satisfies
  AC-3 without hard-coding.
- The default `BackButton` already carries the localized
  `MaterialLocalizations.backButtonTooltip` ("Back") **and** the matching
  semantic label. So the "accessibility tooltip" the task asks for is *already
  present* via the implicit button.
- `BackButton.onPressed` defaults to `Navigator.maybePop` — satisfies AC-14.

### Per-screen check (push-reached, PRD §5 whitelist = settings/**)

Every `leading:` hit returned by grep is a `ListTile`/row leading (an icon
inside the body), **not** an `AppBar` leading. Each AppBar was read directly:

| Screen | AppBar (file:line) | `automaticallyImplyLeading` | AppBar `leading:` override | Verdict |
|--------|--------------------|-----------------------------|----------------------------|---------|
| `SettingsHubScreen` | `settings_hub/settings_hub_screen.dart:41` | default (true) | none | ✅ implicit back arrow |
| `LinkedProvidersScreen` | `settings/linked_providers/linked_providers_screen.dart:54` | default (true) | none (only a Refresh action) | ✅ implicit back arrow |
| `ServerSettingsScreen` | `settings/server/server_settings_screen.dart:52` | default (true) | none | ✅ implicit back arrow |
| `McpCatalogScreen` | `settings/mcp_catalog/mcp_catalog_screen.dart:241` | default (true) | none | ✅ implicit back arrow |
| `McpCommunityScreen` | `settings/mcp_community/mcp_community_screen.dart:41` | default (true) | none (TabBar in `bottom:`) | ✅ implicit back arrow |
| `AgentConfigSyncScreen` | `settings/agent_config_sync/agent_config_sync_screen.dart:405` | default (true) | none | ✅ implicit back arrow |
| `LlmProfilesScreen` | `settings/llm_profiles/llm_profiles_screen.dart:205` | default (true) | none | ✅ implicit back arrow |
| `KnowledgeHealthScreen` | `settings/knowledge_health/knowledge_health_screen.dart:311` | default (true) | none | ✅ implicit back arrow |

All other settings AppBars (`global_mcps`, `mcp_admin`, `dbmcp_projects`,
`mcp/mcp_global`, `rules/*`, `system_prompt`, `mcp_catalog_entry_detail`,
`mcp_community/screens/*`) likewise set only `title:` (± `actions:`) — no
`leading:` and no `automaticallyImplyLeading: false`.

### Out-of-scope push-reached screens (noted, NOT edited)

The Home AppBar and other callers also `push` two screens outside the PRD §5
whitelist — `projects/project_list_screen.dart` and
`projects/project_detail_screen.dart`. Both were grep-checked: neither sets
`automaticallyImplyLeading` nor an AppBar `leading:` override, so their back
arrows already work. They are outside `features/settings/**` / the whitelist,
so they are **left untouched** here (consistent with the T-NV-M1 audit, which
routed `project_list_screen` push work to a FOLLOW-UP).

## Decision: should any screen get an explicit `BackButton()` in `leading:`?

**No.** The task says add one "where helpful for accessibility tooltips."
Because every push-reached AppBar already renders the implicit `BackButton`
(which *already* provides the localized "Back" tooltip + semantic label), an
explicit `BackButton()` would be redundant and would only add risk (e.g.
accidentally suppressing the implicit one on a non-pushed entry). Per PRD §2
scope discipline ("small/contained changes only"), the correct M3 outcome is to
verify-and-document, not to add no-op widgets.

## Regression coverage added

- `SettingsHubScreen` — already covered by T-NV-F3
  (`test/features/settings/settings_hub/settings_hub_screen_test.dart`):
  asserts BackButton appears when pushed and tapping it pops.
- `LinkedProvidersScreen` (the screen T-NV-M2 newly made push-reachable) — new
  test `test/features/settings/linked_providers/linked_providers_screen_test.dart`
  added this iter: pushes the screen with a fake controller (no network) and
  asserts the BackButton renders + pops. Locks in the "no `leading` override"
  invariant against future regressions.

## Conclusion

T-NV-M3 verified: **0 push-reached screens override the implicit back button;
0 production edits needed.** Back arrows (with tooltips/semantics) are present
on all push-reached screens via the framework default. Regression test added
for `LinkedProvidersScreen`.
