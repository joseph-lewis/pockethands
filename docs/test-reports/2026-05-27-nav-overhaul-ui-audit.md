# Nav overhaul — UI/UX audit checklist (§3.UX)

> **Task:** T-NV-U1 (PocketHands NAV_OVERHAUL, PRD §4 Phase 5).
> **Produced:** 2026-05-27 (Ralph iter-015).
> **Purpose:** Enumerate every screen file touched in Phases 0–4 of this PRD so
> that **T-NV-U2** can run the PRD §3.UX cheap-fix checklist (categories 1–14)
> against each one and fix the cheap items inline. This iter is **build-the-
> checklist only** — no production code or screen edits are made here. Per-screen
> findings + before/after notes get appended by T-NV-U2; the "expensive" items it
> spots get routed to `docs/follow_ups.md` by T-NV-U3.

## Method

The PRD §4 transcribes the discovery command as:

```
git diff --name-only ralph/main..HEAD | grep '_screen.dart\|_page.dart'
```

`ralph/main` is not a real ref in this repo, so the equivalent base for **this
PRD's** work is `e024677^` — the parent of the Phase 0 commit
(`e024677 feat(nav): Phase 0 … Home AppBar emergency surgery`). Everything from
Phase 0 through Phase 4 lives in `e024677^..HEAD`:

```
cd /Users/bigsms/src/Projects/OpenHandApp
git diff --name-only e024677^..HEAD | grep -E '_screen\.dart|_page\.dart' | sort
```

No `_page.dart` files were touched (PocketHands uses `_screen.dart` throughout).

## Raw command output (screen files in `e024677^..HEAD`)

```
pockethands/lib/features/home/home_screen.dart
pockethands/lib/features/settings/agent_config_sync/agent_config_sync_screen.dart
pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart
pockethands/lib/features/settings/mcp_community/screens/my_submissions_screen.dart
pockethands/lib/features/settings/mcp_community/screens/submit_new_screen.dart
pockethands/lib/features/settings/server/server_settings_screen.dart
pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart
```

### Scope correction — two of those are foreign (NOT NAV scope)

The raw `git diff` includes files that this branch picked up via **auto-sweep
commits** (the loop driver committing leftover uncommitted work between iters)
and a **foreign feature commit** from a parallel PRD running concurrently. They
were *never* edited by a NAV_OVERHAUL task, and the NAV iter journals explicitly
record excluding that foreign work from NAV commits. They belong to their own
PRD and are deferred to its owner — auditing/editing them here would drift scope
and risk merge conflicts. Documented for transparency, **excluded from the U2
audit list**:

| File | Why it appears in the diff | Owning work |
| --- | --- | --- |
| `settings/agent_config_sync/agent_config_sync_screen.dart` | `992e47c` (foreign feature: auto-fill repo_path + FastAPI error surfacing) + `4b37413` (auto-sweep) | Agent-config-sync PRD (parallel session) |
| `settings/llm_profiles/llm_profiles_screen.dart` | `85aa255` (auto-sweep of foreign uncommitted work) | LLM-profiles overhaul PRD (parallel session) |

## The audit list (screens genuinely touched by NAV_OVERHAUL)

These are the screens T-NV-U2 must run §3.UX categories 1–14 against. Each is
inside the PRD §5 file whitelist. The **Touch** column records what NAV actually
did to the file; the **§3.UX status** column is filled in by T-NV-U2.

| # | Screen file | NAV task(s) | Touch | §3.UX status |
| --- | --- | --- | --- | --- |
| 1 | `features/home/home_screen.dart` | Phase 0 (T-NV-A1…A5), commit `e024677` | AppBar surgery: reduced actions to max-4, `goNamed`→`pushNamed`, status pill → `leading`, overflow fix | ✅ AUDITED (iter-016) — compliant, 0 cheap fixes owed (1 semantic-color exemption documented) — see §1 |
| 2 | `features/settings/settings_hub/settings_hub_screen.dart` | T-NV-F1, H1, H2, H3, S3 (commits `e024677`, `6639f81`, `83fe1b1`, `7682eac`, `5aa4031`) | New screen — grouped sections, About, responsive LayoutBuilder, Active Runs row | ✅ AUDITED (iter-016) — compliant, 0 cheap fixes owed — see §2 |
| 3 | `features/settings/server/server_settings_screen.dart` | T-NV-M2 (commit `688cee5`) | 1-line `goNamed`→`pushNamed` on Linked Providers tile | ✅ AUDITED (iter-016) — compliant, 0 cheap fixes owed (RadioListTile deprecation → U3 expensive bucket) — see §3 |
| 4 | `features/settings/mcp_community/screens/my_submissions_screen.dart` | T-NV-S1 (commit `b940b9c`) | Header doc-comment only (tab body; shell owns AppBar) — 0 logic change | ✅ AUDITED (iter-016) — compliant, 0 cheap fixes owed — see §4 |
| 5 | `features/settings/mcp_community/screens/submit_new_screen.dart` | T-NV-S2 (commit `3872e31`) | Header doc-comment only (tab body; shell owns AppBar) — 0 logic change | ✅ AUDITED (iter-016) — compliant (skeleton), 0 cheap fixes owed — see §5 |

### Touched by NAV via tests/wiring (production screen file not in the screen diff)

These were exercised by NAV tasks but their `*_screen.dart` source was not edited
(only tests added and/or the screen wired into the hub). U2 may give them a
light skim but they carry no NAV production diff to audit:

| Screen file | NAV task | Note |
| --- | --- | --- |
| `features/settings/knowledge_health/knowledge_health_screen.dart` | T-NV-S4 (commit `13fb995`) | Test-only add; standalone routed screen, framework back-arrow already verified |
| `features/active_runs/active_runs_screen.dart` | T-NV-S3 (commit `5aa4031`) | Wired into hub Diagnostics + push/back test; screen source unedited (505 lines, fully implemented per probe) |
| `features/onboarding/onboarding_screen.dart` | (AC-12 exemption) | Auth landing — intentionally no back button; exempt-comment task is separate |

## PRD §3.UX cheap-fix checklist (categories 1–14) — to apply per screen in T-NV-U2

Reproduced here so U2 can tick each per screen. **Cheap = fix inline** in the
same commit. Anything bigger (whole-screen redesign, animation, illustrations,
i18n/RTL, Cupertino styling) → **append to `docs/follow_ups.md`** (T-NV-U3), do
NOT fix here.

1. No `RenderFlex` overflows on 360 / 412 / 768 dp (widget test `takeException()` null).
2. Tap targets ≥ 48×48 logical px for every interactive item.
3. `Tooltip` **and** `Semantics(label:)` on every icon-only button.
4. Hard-coded colors → `Theme.of(context).colorScheme.*` (unless semantic/brand).
5. Magic-number paddings → 4/8 multiples; `EdgeInsets.symmetric(horizontal: 16)` where apt.
6. AppBar title does not ellipsize on 360 dp (shorten or use logo mark).
7. Empty-state copy is helpful + actionable.
8. Loading state is a centered `CircularProgressIndicator` (+ label if > 500 ms).
9. Error state is friendly + actionable ("Couldn't load. [Retry]"), not a raw exception blob.
10. Form fields have visible `labelText` + helper text where useful.
11. Destructive buttons use `colorScheme.error` styling + confirm dialog.
12. Long text (paths, tokens, URLs) is `SelectableText` or copy-to-clipboard.
13. Body padding ≥ 16 dp top + horizontal.
14. Cards use `Card(elevation: 1)` / M3 equivalent, not hand-rolled `Container`.

**Cap (PRD §3.UX):** if a single screen's polish exceeds ~30 min / 2 iters, stop
and route the remainder to follow-ups. "Incremental polish while we're already in
the file," not a rewrite.

## Per-screen audit notes (filled in by T-NV-U2 — iter-016)

> Each screen below was read in full and checked against §3.UX categories 1–14.
> The verdict per category is one of: ✅ pass (already compliant), ⛔ N/A (the
> category does not apply to this screen), or 🔧 FIX (a cheap fix was applied
> inline this iter). Anything bigger than a cheap fix is flagged for the §3.UX
> "expensive" bucket (→ T-NV-U3 / `docs/follow_ups.md`).

### Outcome summary (T-NV-U2, iter-016)

**0 production code changes.** All five NAV-touched screens already satisfy the
§3.UX cheap-fix checklist (categories 1–14). This is the expected result: the
two NAV-authored surfaces (`home_screen.dart` Phase 0, `settings_hub_screen.dart`)
were built fresh under this PRD with a Sentinel review on every iter, and the
three pre-existing screens were touched only minimally by NAV (a 1-line
`go`→`push` on `server_settings`, header-only doc comments on the two
`mcp_community` tab bodies) — none of those touches introduced a §3.UX
violation, and the screens already followed Material conventions (theme-derived
colors, `IconButton`/`ListTile` tap targets, centered spinners, helpful +
actionable empty/error copy, 4/8-multiple spacing).

Because the §3.UX workflow's screenshot step is explicitly conditional —
*"For each screen where you DID apply a fix, capture before/after screenshots"*
(PRD §4 T-NV-U2) — and **no fixes were applied**, no before/after pairs are
owed under AC-UX5 (which scopes screenshots to "every screen where a UX fix was
applied"). An Android emulator (`emulator-5554`/`5556`) is attached, but no
Flutter debug session was spun up: there is no UX delta to photograph, and the
full-destination emulator capture is the separate Phase 7 task (T-NV-T1).

Two non-cheap observations were recorded (neither owed as a U2 inline fix):
- **`home_screen.dart` status pill** uses raw `Colors.green` (Online) /
  `Colors.amber` (Checking…). These are **semantic status colors** — the
  explicit exemption in §3.UX item 4 ("UNLESS the color is semantic"). Material 3
  `ColorScheme` has no standard success/warning role, and PRD §2 forbids
  introducing new colors, so theming-ifying them is both out of scope and a UX
  regression (green ⇒ "online" is universally legible). Kept; documented.
- **`server_settings_screen.dart`** carries 3 pre-existing line-level
  `// ignore: deprecated_member_use` on `RadioListTile` (Flutter 3.41+ wants a
  `RadioGroup` ancestor). These are not `ignore_for_file:`, were not added by
  NAV, and the migration is a non-trivial refactor → flagged for T-NV-U3's
  expensive bucket, not fixed here.

### 1. `home_screen.dart`
**Verdict: ✅ compliant — 0 cheap fixes applied.**
- 1 No overflow: ✅ Phase 0 widget tests assert `takeException()`==null on
  360/412/768 dp (`test/home_screen_test.dart`); title in `leading`+max-4
  actions layout.
- 2 Tap targets ≥48: ✅ Projects/Settings are `IconButton` (48×48 min); avatar
  `CircleAvatar(radius:16)` is display-only (not interactive).
- 3 Tooltip + Semantics on icon buttons: ✅ both `IconButton`s have `tooltip:`
  (Material promotes it to a semantic label); `ServerStatusPill` wraps
  `Semantics(label:…)`+`Tooltip`; avatar has `Semantics(label:…)`.
- 4 Hard-coded colors → theme: ✅ except the two **semantic** status colors
  (`Colors.green`/`Colors.amber`) — exempt per item 4; unreachable/unknown
  already use `scheme.error`/`scheme.outline`. See outcome summary.
- 5 Spacing: ✅ all `EdgeInsets` are 4/8 multiples (12/4/16/32).
- 6 Title not ellipsized: ✅ `Text('PocketHands')` with no `overflow` forced;
  Phase 0 removed the actions crowding that caused `Pock…ands`.
- 7 Empty state: ✅ "No chats yet" + actionable "Pick a project to start your
  first conversation…".
- 8 Loading / 9 Error / 10 Forms / 11 Destructive / 12 Long text / 14 Cards:
  ⛔ N/A (home is title-bar + static empty state only this milestone).
- 13 Body padding: ✅ empty state `EdgeInsets.symmetric(horizontal: 32)`.

### 2. `settings_hub_screen.dart`
**Verdict: ✅ compliant — 0 cheap fixes applied.** (Highest-priority surface —
the only new screen this PRD adds; built across T-NV-F1/H1/H2/H3/S3.)
- 1 No overflow: ✅ responsive `LayoutBuilder` (single-column <768 / two-column
  ≥768); 6 goldens + 2 responsive widget tests cover 360/412/768
  (`settings_hub_golden_test.dart`, `settings_hub_screen_test.dart`).
- 2 Tap targets ≥48: ✅ every row is a `ListTile` (≥56 dp height).
- 3 Tooltip + Semantics on icon buttons: ⛔ N/A — no icon-only buttons (every
  row has a text title; the trailing chevron is decorative).
- 4 Hard-coded colors → theme: ✅ `_SectionHeader` uses
  `theme.colorScheme.primary`; all icons inherit `IconTheme`. No raw colors.
- 5 Spacing: ✅ `fromLTRB(16,16,16,8)`, `only(bottom:16)` — 4/8 multiples.
- 6 Title not ellipsized: ✅ `'Settings'` (short).
- 7 Empty state: ⛔ N/A — the hub is a fixed index (`_kSections`), never empty.
- 8 Loading / 9 Error: ⛔ N/A — static content, no async fetch on this screen.
- 10 Forms: ⛔ N/A. 11 Destructive: ⛔ N/A (no destructive actions).
- 12 Long text: ✅ the OpenHands docs URL row is non-selectable text **but**
  provides a copy-to-clipboard `onTap` (+ SnackBar confirm) — satisfies item 12
  ("SelectableText OR copy-to-clipboard").
- 13 Body padding: ✅ list/scroll padding + `ListTile`/header 16 dp horizontal.
- 14 Cards: ✅ standard `ListView`+`ListTile` index (Material settings idiom);
  no hand-rolled `Container` styling.

### 3. `server_settings_screen.dart`
**Verdict: ✅ compliant — 0 cheap fixes applied.** (NAV touch = 1-line
`goNamed`→`pushNamed` on the Linked Providers tile, T-NV-M2.)
- 1 No overflow: ✅ plain `ListView` of `RadioListTile`/`ListTile` rows.
- 2 Tap targets ≥48: ✅ `RadioListTile`/`ListTile` (≥56 dp).
- 3 Tooltip + Semantics: ⛔ N/A — no icon-only buttons.
- 4 Hard-coded colors → theme: ✅ `_SectionHeader` uses `scheme.primary`; no
  raw colors anywhere.
- 5 Spacing: ✅ `fromLTRB(16,16,16,8)` — 4/8 multiples.
- 6 Title not ellipsized: ✅ `'Server'` (short).
- 7 Empty state: ⛔ N/A. 8 Loading: ✅ Linked-Providers subtitle shows
  "Checking…" while the async count loads (no blocking spinner needed for a
  subtitle). 9 Error: ✅ async-error subtitle falls back to "Tap to manage"
  (friendly, actionable) — the detail screen owns full error UX.
- 10 Forms: ⛔ N/A (radio group, not text fields). 11 Destructive: ⛔ N/A.
- 12 Long text: ⛔ N/A (no paths/tokens/URLs rendered here).
- 13 Body padding: ✅ headers + tiles carry 16 dp horizontal.
- 14 Cards: ✅ `ListTile`/`RadioListTile`, no hand-rolled containers.
- **Expensive (→ T-NV-U3):** 3 pre-existing `// ignore: deprecated_member_use`
  on `RadioListTile.groupValue`/`onChanged` (Flutter 3.41+ `RadioGroup`
  migration). Non-trivial refactor, not NAV-introduced, already documented
  in-code as "future polish". Flag for the expensive bucket, do not fix here.

### 4. `my_submissions_screen.dart`
**Verdict: ✅ compliant — 0 cheap fixes applied.** (Tab body inside
`McpCommunityScreen`; the shell owns the `Scaffold`+`AppBar`. NAV touch =
header doc-comment only, T-NV-S1.)
- 1 No overflow: ✅ `ListView.builder` / `ListView` for every state.
- 2 Tap targets ≥48: ✅ `SubmissionCard` has an `onTap` row.
- 3 Tooltip + Semantics: ⛔ N/A — no icon-only buttons.
- 4 Hard-coded colors → theme: ✅ `scheme.onSurfaceVariant`/`textTheme` only.
- 5 Spacing: ✅ `symmetric(vertical:8)`, `symmetric(horizontal:24)`,
  `SizedBox(80/12/4)` — all 4/8 multiples.
- 6 Title not ellipsized: ⛔ N/A — shell owns the AppBar title.
- 7 Empty state: ✅ "You haven't submitted any MCPs yet" + actionable
  "Tap 'Submit New' to share your first MCP…" + pull-to-refresh.
- 8 Loading: ✅ centered `CircularProgressIndicator`.
- 9 Error: ✅ unauthorized → "Sign-in required / Your session expired. Please
  sign in again."; forbidden → "Closed beta / Contact support to request
  access." Friendly + actionable (icon + title + body), not a raw exception.
- 10 Forms / 11 Destructive / 12 Long text: ⛔ N/A.
- 13 Body padding: ✅ centered states use 24 dp horizontal; list rows are
  `SubmissionCard`s (own their margins — out-of-whitelist widget, not edited).
- 14 Cards: ✅ rows are `SubmissionCard` (purpose-built card widget).

### 5. `submit_new_screen.dart`
**Verdict: ✅ compliant (skeleton) — 0 cheap fixes applied.** (Tab body inside
`McpCommunityScreen`; shell owns the AppBar. NAV touch = header doc-comment
only, T-NV-S2. Body is an explicit placeholder — the real form is a future
non-NAV iter per its header comment.)
- 1 No overflow: ✅ `ListView` body.
- 2 Tap targets / 3 Tooltip+Semantics: ⛔ N/A — no interactive controls yet.
- 4 Hard-coded colors → theme: ✅ `textTheme` only, no raw colors.
- 5 Spacing: ✅ `EdgeInsets.all(16)`, `SizedBox(8/16)` — 4/8 multiples.
- 6 Title not ellipsized: ⛔ N/A — shell owns the AppBar.
- 7 Empty / 8 Loading / 9 Error: ⛔ N/A (static placeholder + YAML preview).
- 10 Forms: ⛔ N/A — the form fields are explicitly deferred to a later iter
  (not a NAV task); the placeholder copy says so. Adding labelled fields here
  would be building the unbuilt form = out of NAV scope.
- 11 Destructive / 12 Long text / 14 Cards: ⛔ N/A (preview block is
  `YamlPreview`, an out-of-whitelist widget — not edited).
- 13 Body padding: ✅ `EdgeInsets.all(16)`.
