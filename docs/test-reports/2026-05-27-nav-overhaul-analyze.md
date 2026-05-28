# NAV_OVERHAUL — Repo-wide `flutter analyze` verification (T-NV-P1)

> **Task:** T-NV-P1 — "Run `flutter analyze` repo-wide. Zero new warnings on touched files. Fix any introduced."
> **Iteration:** iter-018 (2026-05-27)
> **Acceptance criterion:** AC-15 / DoD §6.3 — `flutter analyze` shows zero **new** warnings on **touched** files; no new `// ignore_for_file:` directives.

## Command

```
cd pockethands && flutter analyze        # repo-wide
```

## Result — repo-wide

`4 issues found.` — exit code `1`. All four are pre-existing and live in files
this PRD **never touched** (confirmed: none appear in `git diff --name-only e024677^..HEAD`,
i.e. unchanged across the entire branch from the NAV base commit `e024677^`):

| Sev | File | Lint | Note |
|-----|------|------|------|
| warning | `test/features/projects/project_list_screen_provider_filter_test.dart:53` | `unused_element_parameter` | optional param `statusCode` never supplied |
| info | `test/features/settings/linked_providers/gitlab_link_service_test.dart:31` | `depend_on_referenced_packages` | imports `flutter_web_auth_2_platform_interface` |
| info | `test/features/settings/linked_providers/gitlab_link_service_test.dart:32` | `depend_on_referenced_packages` | imports `plugin_platform_interface` |
| info | `test/features/settings/linked_providers/gitlab_link_service_test.dart:91` | `no_leading_underscores_for_local_identifiers` | local `_saved` |

Both files are **out of scope** for NAV_OVERHAUL:
- `project_list_screen_provider_filter_test.dart` — projects feature; `project_list_screen` is the OUT-of-whitelist site flagged for FOLLOW-UP in T-NV-M1 (iter-004).
- `gitlab_link_service_test.dart` — linked-providers **service** test (not the screen test the PRD added). Pre-existing.

Per the project guardrails / DoD §6.3, **existing warnings on untouched files are out of scope.**
None were introduced by this PRD, so none are fixed here.

## Result — scoped to PRD-touched files

```
flutter analyze \
  lib/features/home/home_screen.dart \
  lib/features/settings/settings_hub/settings_hub_screen.dart \
  lib/features/settings/server/server_settings_screen.dart \
  lib/features/settings/mcp_community/screens/my_submissions_screen.dart \
  lib/features/settings/mcp_community/screens/submit_new_screen.dart \
  lib/app.dart
```

→ **`No issues found!`** (exit code `0`).

The PRD-touched **test** files (`settings_hub_screen_test.dart`,
`settings_hub_golden_test.dart`, `my_submissions_screen_test.dart`,
`submit_new_screen_test.dart`, `active_runs_screen_test.dart`,
`knowledge_health_screen_test.dart`, `linked_providers_screen_test.dart`,
`home_screen_test.dart`) are likewise clean — none appear in the repo-wide
issue list above.

## Verdict

- ✅ **Zero new analyzer issues on any file this PRD touched** (production + tests).
- ✅ **No new `// ignore_for_file:` directives introduced** (the only `// ignore:` comments are the 3 pre-existing `deprecated_member_use` on `server_settings_screen.dart`'s `RadioListTile`, documented as the §3.UX "expensive bucket" follow-up in T-NV-U3 / iter-017 — not new).
- ⏭️ The 4 repo-wide issues are pre-existing in untouched, out-of-scope files → no fix owed (DoD §6.3).

**AC-15 / DoD §6.3 satisfied. No production fixes required for T-NV-P1.**
