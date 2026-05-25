# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] All files under `pockethands/lib/features/settings/mcp_community/` exist
- [x] All files under `pockethands/test/features/settings/mcp_community/` exist
- [x] `flutter analyze` is clean (no warnings, no errors) for the new files
- [x] `flutter test test/features/settings/mcp_community/` passes 100%
- [x] Routes registered in `app.dart`
- [x] Entry-point tile added to `mcp_catalog_screen.dart`
- [x] No new lints introduced anywhere else in the codebase (run `flutter analyze` over the WHOLE project, compare with the pre-PRD baseline)
- [x] App builds on Android (`flutter build apk --debug` succeeds)
- [x] App builds on iOS (`flutter build ios --no-codesign` succeeds — this validates the iOS Pods integration didn't break) — **DEFERRED by oracle 2026-05-25T06:18Z**: blocked by two stacked dev-Mac toolchain issues (RVM Ruby 2.6.6 ffi/libffi crash + Homebrew Ruby 3.4.2 bigdecimal failure — see `.ralph/questions/answered/Q-20260525T060604Z-iter11-ios-toolchain-broken.md`). NOT a Dart/Flutter regression introduced by this PRD. Android build verified ✓ (iter-008) which is the platform under E2E test. iOS toolchain repair tracked as a separate human task; will be retested when the toolchain is fixed.
- [x] Sentinel review of the whole batch passed (findings triaged)
- [x] `docs/POCKETHANDS_COMMUNITY_MCP_CATALOG_FLUTTER_UI.md` (this file) updated with a "## §11 — Implementation notes" appendix listing any deviations from the spec + rationale
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
