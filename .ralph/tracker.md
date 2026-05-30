# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] `rg -i 'pockethands' pockethands/lib pockethands/test` returns **no user-visible string or symbol** still naming the old product. (Remaining hits, if any, are only in: comments the PRD marked low-priority, OR the `package:pockethands/` imports + `name: pockethands` which are intentionally kept.)
- [x] `rg 'PocketHandsApp' pockethands/` → **zero** results.
- [x] App-bar title, onboarding welcome, server-url step, settings about dialog, "GoCode Docs" tile, share-intake title all read **GoCode**.
- [x] Android `android:label="GoCode"`; iOS `CFBundleDisplayName` = `GoCode`.
- [x] `assets/branding/gocode_logo.svg` exists, opens, renders a `>_`-style GoCode mark, and contains **no "PH"**.
- [x] `tool/generate_branding.py` produces the GoCode mark (no "PH" in the generated PNGs); the four source PNGs are regenerated + committed.
- [x] `pubspec.yaml` `adaptive_icon_background` updated to the new bg; branding comments no longer say "PH".
- [x] Identifiers in §7 are **unchanged** (package name, bundle id, applicationId, `oh://` scheme, `oh.jeltechsolutions.com`).
- [x] `flutter analyze` clean; `flutter test` **green** (all assertions updated).
- [ ] `docs/GOCODE_REBRAND_SUMMARY.md` written.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
