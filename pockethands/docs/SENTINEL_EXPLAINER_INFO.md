---
tags: [pockethands, openhandapp, sentinel, ux, copy, info-button, onboarding, llm-profiles]
date: 2026-06-01
status: shipped
prd: .ralph/prd.md
---

# Sentinel Explainer — Info Button + Copy

> One-line summary for future sessions: the **"Default Sentinel Review Model"**
> tile on the LLM Profiles screen now carries a compact `info_outline` button
> (`ValueKey('default_sentinel_review_profile_info')`) that opens an **"About
> Sentinel"** dialog explaining, in plain language, that Sentinel is an
> *independent* code reviewer using a *separate AI model* that can *catch
> mistakes the GoCode agent missed*. The Global MCPs "Sentinel" row one-liner
> was also expanded. Purely additive copy + one reused info affordance — no
> behaviour change.

This documents the outcome of the PRD
`docs/POCKETHANDS_SENTINEL_EXPLAINER_INFO_PRD_2026-05-31.md` (mirrored into
`.ralph/prd.md` for the run), shipped by the Ralph autonomous loop, iters 1–13,
2026-06-01.

## Summary

Joseph noticed that the app offered to change Sentinel's model but never
explained **what Sentinel even is** — the name means nothing to a first-time
user, even though Sentinel is a selling point. The only Sentinel descriptions
in the codebase lived in the catalog YAML and the agent-facing bundled rule —
never surfaced in the UI. This change makes Sentinel legible to a first-timer
by reusing the app's existing info-button + dialog pattern.

## What Changed

- **Info button on the Sentinel model tile (AC-1).** `DefaultSentinelReviewProfileTile`'s
  `trailing` changed from a bare `Icon(Icons.chevron_right)` to a
  `Row(mainAxisSize: MainAxisSize.min, …)` of `[info IconButton, chevron_right]`.
  The info button is 18px, compact, tooltipped (`"What is Sentinel?"`), and keyed
  `ValueKey('default_sentinel_review_profile_info')`.
- **"About Sentinel" dialog (AC-2).** A private top-level `_showSentinelInfoDialog(context)`
  opens a `SimpleDialog` titled "About Sentinel" with two plain-language
  paragraphs + a right-aligned "Got it" dismiss button — copying the shape of
  `_showInfoDialog` in `knowledge_health_screen.dart`. The copy preserves the
  three core ideas: *independent* reviewer, *separate/different AI model*,
  *catches mistakes the agent missed*.
- **Centralized strings (AC-3).** All new copy lives in a new `SentinelStrings`
  class (private const ctor, pure constants), mirroring `KnowledgeHealthStrings`
  — the seam for a future localisation migration. No inlined dialog literals.
- **Global MCPs row clarified (AC-4, secondary).** The Global MCPs "Sentinel"
  row `description` was expanded from `"AI code review on every change"` to
  `"Independent AI code reviewer — a second opinion on every change"`. A per-row
  info affordance is **[DEFERRED — no per-row info pattern]** on that screen (its
  rows have no info dialog), which the PRD explicitly allows.
- **Rebrand-consistent (AC-6).** Copy says "the GoCode agent" and keeps the
  reviewer name "Sentinel" as-is (the point is to EXPLAIN the name, not rename
  it).

## Design Decisions

- **Reuse, don't reinvent.** The PRD mandated matching the established
  `_InfoIconButton` + `_showInfoDialog` / `SimpleDialog` pattern from
  `knowledge_health_screen.dart` and the `KnowledgeHealthStrings`
  centralized-copy convention, rather than inventing a new dialog style.
- **Tap isolation (AC-5).** The info `IconButton` has its OWN `onPressed` and is
  a separate hit target inside `trailing`, so it swallows the tap — tapping the
  info icon opens the explainer and does NOT trigger `_pickSentinelProfile`
  (the `ListTile.onTap`). The model picker, sync chip, feature flags, and
  routing are all unchanged.
- **No behaviour change.** Purely additive UI copy + an info dialog. The
  `SentinelSyncChip` and `_pickSentinelProfile` logic were left untouched.

## Where the Explainer Lives

- **Tile + dialog:** LLM Profiles screen (`/settings/profiles`), on the "Default
  Sentinel Review Model" tile — the exact place the user noticed the gap.
- **Copy source of truth:** `SentinelStrings`
  (`pockethands/lib/features/settings/llm_profiles/sentinel_strings.dart`).

## Key Files

- `pockethands/lib/features/settings/llm_profiles/sentinel_strings.dart` — **new.**
  `SentinelStrings` holder class: `infoIconTooltip`, `infoTitle`,
  `infoParagraph1`, `infoParagraph2`, `infoDismiss`.
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart` —
  `DefaultSentinelReviewProfileTile.build()` (`trailing` Row, ~595–613) +
  `_showSentinelInfoDialog(BuildContext)` (~664–685).
- `pockethands/lib/features/settings/global_mcps_screen.dart` — expanded
  `sentinel` catalog entry `description` (~94–97).
- `pockethands/test/features/settings/llm_profiles/default_sentinel_review_profile_info_test.dart`
  — **new** widget test.

## Reused Info-Button Pattern

For future explainers, copy this same shape:

1. Centralize copy in a `*Strings` holder class (private const ctor, pure
   constants) — the l10n seam.
2. Add a compact `IconButton(Icons.info_outline, size: 18)` with a `tooltip`,
   a stable `ValueKey`, `VisualDensity.compact`, and its own `onPressed`.
3. Open a `SimpleDialog` (title + two `bodyMedium` paragraphs + right-aligned
   dismiss `TextButton`).
4. Keep the host tile's `onTap` intact — the `IconButton` is a separate hit
   target, so tap isolation holds for free.

## Testing

- **Widget test** (`default_sentinel_review_profile_info_test.dart`) asserts:
  the info button exists by `ValueKey('default_sentinel_review_profile_info')`;
  tapping it shows a dialog titled "About Sentinel" preserving the three core
  ideas; and tapping it does NOT navigate to the model picker (tap isolation).
- `flutter analyze` clean across the touched files; existing llm_profiles /
  sentinel tests stayed green (verified iters 11/T-5).
- Sentinel review of the full PRD diff passed (`pass_with_warnings`, 0 Critical;
  iter 12 / T-6).

## Side Effects

None. No backend, no `.pockethands-patches/` overlay, no `mcp-catalog/*.yml`
change, no Sentinel behaviour / model-selection change. Additive UI copy only.
