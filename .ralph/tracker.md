# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **AC-1 — Info affordance on the Sentinel model tile.** The "Default Sentinel Review Model" tile gains an `info_outline` button (matching `_InfoIconButton` style: 18px, tooltip, `ValueKey('default_sentinel_review_profile_info')`, compact). Tapping it opens an explanation dialog. Placement: in the tile's `trailing` as a `Row` [info button, then the existing `chevron_right`], OR as a small info button in the subtitle area — pick whichever keeps the tile tappable for the picker (the info button must NOT trigger `_pickSentinelProfile`; it has its own `onPressed`).
- [ ] **AC-2 — The explanation dialog is clear to a first-timer.** Title: "About Sentinel". Body (2 short paragraphs) explains, in plain language: (p1) Sentinel is an independent second-opinion code reviewer that runs after the GoCode agent makes changes, using a SEPARATE AI model so it can catch mistakes the agent itself might miss; (p2) that's why you can pick its model separately — a different model gives a genuinely independent opinion; it's advisory (you always have the final say) and it's one of GoCode's quality features. Exact copy in §3.2 (Ralph may refine wording but MUST keep the "different model = independent second opinion = catches bugs the agent missed" core).
- [ ] **AC-3 — Centralized strings.** New copy lives in a `SentinelStrings` class (mirroring `KnowledgeHealthStrings`: private const ctor, pure constants) in a new file `llm_profiles/sentinel_strings.dart` (or a shared sentinel feature dir). No inlined string literals for the new dialog copy.
- [ ] **AC-4 — Global MCPs row clarified (secondary).** On the Global MCPs "Sentinel" tile, EITHER expand the one-liner to something a bit clearer (e.g. "Independent AI code reviewer — a second opinion on every change") AND/OR add a matching info affordance. If the Global MCPs screen has no per-row info pattern and adding one is non-trivial, expanding the `description` string is sufficient; mark the info-button part `[DEFERRED — no per-row info pattern]`. Do NOT block the PRD on AC-4's info button — the tile-on-profiles screen (AC-1/2) is the primary deliverable.
- [ ] **AC-5 — No behaviour/regression.** `flutter analyze` clean; existing Sentinel tile/picker/sync-chip behaviour unchanged; the info button does not hijack the tile tap. Add a widget test asserting the info button exists by its `ValueKey` and that tapping it shows the dialog with the "About Sentinel" title.
- [ ] **AC-6 — Rebrand-consistent.** Copy says "the GoCode agent" and keeps "Sentinel" as the reviewer name (per §0 rule 4).
- [ ] **T-1** — Create `sentinel_strings.dart` (`SentinelStrings`) with tooltip, title, two paragraphs, dismiss — per §3.1/§3.2. (AC-3, AC-2, AC-6)
- [ ] **T-2** — Add the `info_outline` button + `_showSentinelInfoDialog` to `DefaultSentinelReviewProfileTile`, with tap isolation from the picker. (AC-1, AC-5)
- [ ] **T-3** — Expand the Global MCPs sentinel `description` (+ optional info affordance, else `[DEFERRED]`). (AC-4)
- [ ] **T-4** — Widget test (info button present, dialog shows "About Sentinel", tap isolation). (AC-5)
- [ ] **T-5** — `flutter analyze` clean + existing tests green; confirm copy says "the GoCode agent" and keeps "Sentinel". (AC-5, AC-6)
- [ ] **T-6** — Sentinel review of the diff; triage; record verdicts. (quality gate)
- [ ] **T-7** — `/docs` summary (`SENTINEL_EXPLAINER_INFO.md`) per the project-docs-generation rule (what Sentinel is, where the explainer lives, the reused info-button pattern).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
