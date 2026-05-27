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
| 1 | `features/home/home_screen.dart` | Phase 0 (T-NV-A1…A5), commit `e024677` | AppBar surgery: reduced actions to max-4, `goNamed`→`pushNamed`, status pill → `leading`, overflow fix | PENDING (T-NV-U2) |
| 2 | `features/settings/settings_hub/settings_hub_screen.dart` | T-NV-F1, H1, H2, H3, S3 (commits `e024677`, `6639f81`, `83fe1b1`, `7682eac`, `5aa4031`) | New screen — grouped sections, About, responsive LayoutBuilder, Active Runs row | PENDING (T-NV-U2) — **highest priority (new surface)** |
| 3 | `features/settings/server/server_settings_screen.dart` | T-NV-M2 (commit `688cee5`) | 1-line `goNamed`→`pushNamed` on Linked Providers tile | PENDING (T-NV-U2) |
| 4 | `features/settings/mcp_community/screens/my_submissions_screen.dart` | T-NV-S1 (commit `b940b9c`) | Header doc-comment only (tab body; shell owns AppBar) — 0 logic change | PENDING (T-NV-U2) |
| 5 | `features/settings/mcp_community/screens/submit_new_screen.dart` | T-NV-S2 (commit `3872e31`) | Header doc-comment only (tab body; shell owns AppBar) — 0 logic change | PENDING (T-NV-U2) |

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

## Per-screen audit notes (filled in by T-NV-U2)

> Stubs below — T-NV-U2 appends findings + which of categories 1–14 were fixed,
> plus before/after screenshot filenames (if an emulator session is available)
> under `docs/test-reports/screenshots/2026-05-27-nav-overhaul/ui-polish/`.

### 1. `home_screen.dart`
_T-NV-U2: pending._

### 2. `settings_hub_screen.dart`
_T-NV-U2: pending._

### 3. `server_settings_screen.dart`
_T-NV-U2: pending._

### 4. `my_submissions_screen.dart`
_T-NV-U2: pending._

### 5. `submit_new_screen.dart`
_T-NV-U2: pending._
