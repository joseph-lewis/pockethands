---
tags: [project-doc, openhandapp, sentinel, ux, copy, info-button, onboarding, prd]
date: 2026-05-31
status: planned
---

# PocketHands — Explain What "Sentinel" Is (Info Button + Copy) (PRD)

> **Status**: Drafted 2026-05-31 by Claude/Cursor for an autonomous Ralph loop.
>
> **Author intent (verbatim spirit)**: Joseph noticed: *"in the app I also noticed
> sentinel offered to change the model its using but didn't describe what sentinel
> even is? sentinel is a selling point in this app so make it clear or add an info
> button so people know what sentinel actually is.. the name means nothing."*
>
> **The gap (verified 2026-05-31, see §1)**: The app exposes a **"Default Sentinel
> Review Model"** tile on the LLM Profiles screen (`/settings/profiles`) whose only
> copy is *"Sentinel will use this model when reviewing your code. Defaults to your
> active profile."* — which **assumes the user already knows what Sentinel is**.
> Nowhere in the UI does it explain that Sentinel is an **independent second-opinion
> code reviewer that uses a DIFFERENT AI model from the coding agent to catch bugs
> the agent missed**. That plain-language description exists only in the catalog
> YAML (`sentinel.yml` `description`) and the agent-facing bundled rule
> (`rules/sentinel.md`) — never surfaced to the user. The Global MCPs "Sentinel"
> row shows only the one-liner *"AI code review on every change."* Sentinel is a
> selling point, so this PRD makes it legible to a first-time user.
>
> **Scope**: Flutter-only, copy + one reusable info affordance. No backend, no
> overlay, no catalog change. Small, low-risk, additive.
>
> **Master deploy runbook (authoritative for build/deploy)**:
> `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.

---

## §0 — Hard rules (re-stated from AGENTS.md because they bite)

1. **Flutter-only change.** No backend Python, no `.pockethands-patches/` overlay,
   no `mcp-catalog/*.yml` edit. All work is under `pockethands/lib/`.
2. **Commit per task** (≤150 LOC each). Commit BEFORE any branch op so Ralph's
   stash/pop cycle can't eat work (AGENTS.md rule #5).
3. **Match existing conventions.** Reuse the app's established info-button + dialog
   pattern (`_InfoIconButton` + `_showInfoDialog`/`SimpleDialog` in
   `knowledge_health_screen.dart`) and the centralized-strings-class convention
   (`KnowledgeHealthStrings`). Do NOT invent a new dialog style.
4. **Honour the GoCode rebrand terminology.** The codebase is mid-rebrand
   (PocketHands → GoCode). Existing copy says "the GoCode agent" (see
   `knowledge_health_strings.dart:29,48`). New copy MUST say "the GoCode agent"
   (NOT "PocketHands agent", NOT "the assistant"). Keep the product/reviewer name
   **"Sentinel"** as-is — the point is to EXPLAIN the name, not rename it. If the
   rebrand PRD has already renamed "Sentinel" to something else by the time this
   runs, defer to that name and explain THAT name instead (check
   `docs/GOCODE_REBRAND_PRD_2026-05-30.md` first).
5. **No behaviour change.** This is purely additive UI copy + an info dialog. The
   model picker, sync chip, feature flags, and routing all stay exactly as-is.
6. **Accessibility.** The info button needs a `tooltip` and a stable `ValueKey`
   (so the widget/integration tests can find it), exactly like the existing
   `_InfoIconButton`.

---

## §1 — What exists today (verified 2026-05-31)

### 1.1 — The Sentinel model tile (where the user noticed the gap)

`pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`:

- `DefaultSentinelReviewProfileTile` (class @ ~line 569).
- `static const String label = 'Default Sentinel Review Model';` (~573)
- `static const String helperText = 'Sentinel will use this model when reviewing
  your code. Defaults to your active profile.';` (~576-578)
- The tile's `build()` renders a `ListTile` with `leading: Icon(Icons.policy_outlined)`,
  `title: Text(label)`, a `subtitle` (Currently: <model> / Not configured…),
  and `trailing: Icon(Icons.chevron_right)` (~581-597).
- Mounted in the screen body behind `featureSentinelReviewProfilePickerProvider`
  (default true), directly below the Ralph loop model tile (~697-700).
- The screen's `AppBar` (title `'LLM Profiles'`, ~684) currently has **no
  `actions:`** — no info button anywhere on the screen.

There is also a `SentinelSyncChip`
(`llm_profiles/widgets/sentinel_sync_chip.dart`) — sync status only, NOT an
explanation. Leave it untouched.

### 1.2 — The only Sentinel descriptions that exist (none shown to the user)

- **Global MCPs row** (`global_mcps_screen.dart` ~90-98):
  `description: 'AI code review on every change'` — a one-liner subtitle, no info
  dialog on that screen.
- **Catalog YAML** (`mcp-catalog/sentinel.yml:5`): *"Sentinel — second-opinion code
  review (DIFFERENT model from agent's). …"* — never surfaced in UI.
- **Bundled rule** (`mcp-catalog/rules/sentinel.md:8-15`): *"Sentinel is an
  independent code-review engine. It uses a DIFFERENT model from yours and is
  designed to catch bugs you missed."* — agent-facing, never shown to the user.

### 1.3 — The pattern to reuse (already in the app, already tested)

`pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart`:

- `_InfoIconButton` (~591-608): an `IconButton(Icons.info_outline, size: 18)` with
  a `tooltip`, `ValueKey`, compact density.
- `_showInfoDialog(context, {title, paragraph1, paragraph2})` (~125-148): a
  `SimpleDialog` with two paragraphs + a right-aligned "Got it" `TextButton`.
- Usage example (info icon in a card title row): ~378-383.

Centralized copy: `knowledge_health/knowledge_health_strings.dart`
(`class KnowledgeHealthStrings`, private const ctor, pure string constants — the
seam for a future l10n migration). New Sentinel copy follows the SAME convention.

---

## §2 — What "done" means (acceptance criteria)

- [ ] **AC-1 — Info affordance on the Sentinel model tile.** The "Default Sentinel
  Review Model" tile gains an `info_outline` button (matching `_InfoIconButton`
  style: 18px, tooltip, `ValueKey('default_sentinel_review_profile_info')`,
  compact). Tapping it opens an explanation dialog. Placement: in the tile's
  `trailing` as a `Row` [info button, then the existing `chevron_right`], OR as a
  small info button in the subtitle area — pick whichever keeps the tile tappable
  for the picker (the info button must NOT trigger `_pickSentinelProfile`; it has
  its own `onPressed`).
- [ ] **AC-2 — The explanation dialog is clear to a first-timer.** Title:
  "About Sentinel". Body (2 short paragraphs) explains, in plain language: (p1)
  Sentinel is an independent second-opinion code reviewer that runs after the
  GoCode agent makes changes, using a SEPARATE AI model so it can catch mistakes
  the agent itself might miss; (p2) that's why you can pick its model separately —
  a different model gives a genuinely independent opinion; it's advisory (you
  always have the final say) and it's one of GoCode's quality features. Exact copy
  in §3.2 (Ralph may refine wording but MUST keep the "different model =
  independent second opinion = catches bugs the agent missed" core).
- [ ] **AC-3 — Centralized strings.** New copy lives in a `SentinelStrings` class
  (mirroring `KnowledgeHealthStrings`: private const ctor, pure constants) in a
  new file `llm_profiles/sentinel_strings.dart` (or a shared sentinel feature
  dir). No inlined string literals for the new dialog copy.
- [ ] **AC-4 — Global MCPs row clarified (secondary).** On the Global MCPs
  "Sentinel" tile, EITHER expand the one-liner to something a bit clearer (e.g.
  "Independent AI code reviewer — a second opinion on every change") AND/OR add a
  matching info affordance. If the Global MCPs screen has no per-row info pattern
  and adding one is non-trivial, expanding the `description` string is sufficient;
  mark the info-button part `[DEFERRED — no per-row info pattern]`. Do NOT block
  the PRD on AC-4's info button — the tile-on-profiles screen (AC-1/2) is the
  primary deliverable.
- [ ] **AC-5 — No behaviour/regression.** `flutter analyze` clean; existing
  Sentinel tile/picker/sync-chip behaviour unchanged; the info button does not
  hijack the tile tap. Add a widget test asserting the info button exists by its
  `ValueKey` and that tapping it shows the dialog with the "About Sentinel" title.
- [ ] **AC-6 — Rebrand-consistent.** Copy says "the GoCode agent" and keeps
  "Sentinel" as the reviewer name (per §0 rule 4).

---

## §3 — Implementation plan (Flutter-only)

### §3.1 — New strings file (AC-3)

Create `pockethands/lib/features/settings/llm_profiles/sentinel_strings.dart`,
mirroring `KnowledgeHealthStrings` exactly (header comment noting the l10n seam,
`class SentinelStrings { const SentinelStrings._(); ... }`, pure constants):

```dart
class SentinelStrings {
  const SentinelStrings._();

  static const String infoIconTooltip = 'What is Sentinel?';
  static const String infoTitle = 'About Sentinel';
  // p1/p2 below (see §3.2 for the exact copy)
  static const String infoParagraph1 = ...;
  static const String infoParagraph2 = ...;
  static const String infoDismiss = 'Got it';
}
```

### §3.2 — The explanation copy (AC-2) — recommended wording

> **Title:** About Sentinel
>
> **Paragraph 1:** "Sentinel is an independent code reviewer. After the GoCode
> agent makes changes, Sentinel reviews them using a *separate* AI model — a
> genuine second opinion that can catch mistakes the agent itself might miss."
>
> **Paragraph 2:** "That's why you can choose Sentinel's model here: a different
> model gives a more independent review. Sentinel is advisory — you always have
> the final say — and it's one of the quality features that sets GoCode apart."
>
> **Dismiss:** Got it

(Ralph may polish the wording but MUST preserve the three core ideas: *independent*,
*different/separate model*, *catches bugs the agent missed*.)

### §3.3 — Wire the info button onto the tile (AC-1)

In `DefaultSentinelReviewProfileTile.build()`
(`llm_profiles_screen.dart` ~581-597), change the `ListTile.trailing` from a bare
`Icon(Icons.chevron_right)` to a `Row(mainAxisSize: MainAxisSize.min, children:
[<info button>, Icon(Icons.chevron_right)])`. The info button:

```dart
IconButton(
  key: const ValueKey('default_sentinel_review_profile_info'),
  tooltip: SentinelStrings.infoIconTooltip,
  icon: const Icon(Icons.info_outline, size: 18),
  visualDensity: VisualDensity.compact,
  padding: EdgeInsets.zero,
  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
  onPressed: () => _showSentinelInfoDialog(context),
)
```

Add a private `_showSentinelInfoDialog(BuildContext)` to the tile (or a small
shared helper) that opens a `SimpleDialog` titled `SentinelStrings.infoTitle`
with the two paragraphs + a right-aligned "Got it" `TextButton` — copy the shape
of `_showInfoDialog` in `knowledge_health_screen.dart:125-148`. Since
`DefaultSentinelReviewProfileTile` is a `ConsumerWidget`, the dialog helper can be
a top-level/private function taking `context` (no ref needed).

**Tap isolation (AC-5):** the info `IconButton` has its OWN `onPressed`; the
`ListTile.onTap` still calls `_pickSentinelProfile`. Tapping the info icon must
NOT open the model picker. Verify the `IconButton` swallows the tap (it does by
default — it's a separate hit target inside `trailing`).

### §3.4 — Global MCPs row (AC-4, secondary)

In `global_mcps_screen.dart` (~90-98) expand the sentinel catalog entry's
`description` to e.g. `'Independent AI code reviewer — a second opinion on every
change'`. IF a per-row info affordance is cheap to add (matching whatever pattern
the screen uses), add one pointing at the same `SentinelStrings` dialog;
otherwise `[DEFERRED — no per-row info pattern]` and the expanded description is
enough.

### §3.5 — Do NOT touch

- `SentinelSyncChip` (sync status, not explanation).
- The model picker logic / `_pickSentinelProfile` / feature flags / routing.
- `sentinel.yml`, `rules/sentinel.md`, any backend/overlay.
- The "Sentinel" name itself (explain it, don't rename — §0 rule 4).

---

## §4 — Tests (AC-5)

- Add a widget test (next to existing llm_profiles tests) asserting:
  - the info button exists by `ValueKey('default_sentinel_review_profile_info')`;
  - tapping it shows a dialog containing the "About Sentinel" title text;
  - tapping the info button does NOT navigate to the model picker (the picker tap
    handler is not invoked) — i.e. tap isolation holds.
- `flutter analyze` must be clean.
- Existing llm_profiles / sentinel tests must stay green.

Run: `cd pockethands && flutter analyze && flutter test`
(or the narrowest test target that covers `llm_profiles_screen`).

---

## §5 — Tracker (Ralph flips these as it ships)

- [ ] **T-1** — Create `sentinel_strings.dart` (`SentinelStrings`) with tooltip,
  title, two paragraphs, dismiss — per §3.1/§3.2. (AC-3, AC-2, AC-6)
- [ ] **T-2** — Add the `info_outline` button + `_showSentinelInfoDialog` to
  `DefaultSentinelReviewProfileTile`, with tap isolation from the picker. (AC-1, AC-5)
- [ ] **T-3** — Expand the Global MCPs sentinel `description` (+ optional info
  affordance, else `[DEFERRED]`). (AC-4)
- [ ] **T-4** — Widget test (info button present, dialog shows "About Sentinel",
  tap isolation). (AC-5)
- [ ] **T-5** — `flutter analyze` clean + existing tests green; confirm copy says
  "the GoCode agent" and keeps "Sentinel". (AC-5, AC-6)
- [ ] **T-6** — Sentinel review of the diff; triage; record verdicts. (quality gate)
- [ ] **T-7** — `/docs` summary (`SENTINEL_EXPLAINER_INFO.md`) per the
  project-docs-generation rule (what Sentinel is, where the explainer lives, the
  reused info-button pattern).

---

## §6 — Out of scope (explicitly)

- Renaming "Sentinel" (this PRD EXPLAINS the name; the rebrand PRD owns any
  renaming — §0 rule 4).
- Any change to Sentinel's behaviour, model-selection logic, or sync chip.
- Backend / overlay / catalog YAML changes.
- A full onboarding/tour of all quality features (this is the single Sentinel
  explainer the user asked for; a broader feature tour is a separate effort).
- Localisation (`AppLocalizations`) migration — the `SentinelStrings` class is the
  seam for it later, but the migration itself is out of scope here.
