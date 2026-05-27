# MCP Privacy & Isolation — consolidated UI/UX audit (T-MP-40 / AC-Q4)

**Date:** 2026-05-27
**Task:** T-MP-40 — "Apply the `POCKETHANDS_NAV_OVERHAUL.md` §3.UX checklist to
every screen touched in Phases 1–3 that wasn't already audited inline. Save audit
notes here."
**Checklist source:** `docs/POCKETHANDS_NAV_OVERHAUL.md` §3.UX (14 cheap-fix
categories + the "expensive" deferral bucket).
**Scope:** the Flutter surfaces touched by Phases 1–3 of
`POCKETHANDS_MCP_PRIVACY_AND_ISOLATION` (catalog privacy, the Submit-New form,
the Marionette catalog row). Phase 4 is server-overlay Python — no Flutter UI, so
out of §3.UX scope.

---

## 1. What "already audited inline" means

Three Phase 1–3 tasks ran the §3.UX checklist as part of their own iter and
fixed cheap items in the same commit. T-MP-40 does **not** re-open those — it
records their outcomes here for a single-page view and then runs a **fresh** pass
over the only Phase-2 surfaces that never got a dedicated checklist run: the two
embedded form widgets (`yaml_preview.dart`, `yaml_form_builder.dart`).

Every "expensive" finding from the inline audits is already filed under the
`## POCKETHANDS_MCP_PRIVACY_AND_ISOLATION` section of `docs/follow_ups.md`
(triaged `[low]`/`[medium]`) — this doc cross-references them rather than
re-filing.

---

## 2. Screen-by-screen status table

| # | Surface (file) | Phase | §3.UX status | Cheap fixes applied | Expensive → follow_ups |
|---|----------------|-------|--------------|---------------------|------------------------|
| 1 | `mcp_catalog/mcp_catalog_screen.dart` | 1 | audited inline (iter-010, T-MP-9) | Retry button on error state (item 9) | status-dot semantic colors `[low]`; Container-vs-`Card` restyle `[medium]` |
| 2 | `mcp_catalog/mcp_catalog_entry_detail_screen.dart` | 1 | audited inline (iter-010, T-MP-9) | `SelectableText.rich` on diagnostic rows (item 12) | detail-header raw-status consistency `[low]` |
| 3 | `mcp_community/screens/submit_new_screen.dart` | 2 | audited inline (iter-024, T-MP-18) | none needed — clean | (route-without-Scaffold, `[medium]`, filed under T-MP-17) |
| 4 | `mcp_community/screens/my_submissions_screen.dart` | 2 | audited inline (iter-024, T-MP-18) | 88dp bottom padding so the extended FAB doesn't hide the last card (item 1); empty-state copy now points at the on-screen FAB (item 7) | — |
| 5 | `mcp_community/mcp_community_screen.dart` | 2 | audited inline (iter-024, T-MP-18) | none needed — clean | TabBar crowds on 360dp when admin sees a 3rd tab `[low, admin-only]` |
| 6 | `global_mcps_screen.dart` (Marionette opt-in row) | 3 | audited inline (iter-030, T-MP-24) | stale copy `'~2 GB emulator (max 3 users concurrent)'` → `'~2 GB emulator'` (item 7 accuracy) | none owed — see `2026-05-27-mcp-privacy-marionette-catalog-row.md` |
| 7 | `mcp_community/widgets/yaml_preview.dart` | 2 | **fresh pass (T-MP-40, this doc)** | none needed — clean | — |
| 8 | `mcp_community/widgets/yaml_form_builder.dart` | 2 | **fresh pass (T-MP-40, this doc)** | N/A — no UI (pure YAML emitter) | — |

> `mcp_catalog/mcp_catalog_service.dart` is a data/parsing layer (no widgets) and
> is therefore not a §3.UX target. Listed here only to confirm it was considered
> and excluded.

---

## 3. Fresh §3.UX pass — `yaml_preview.dart`

Read-only monospace YAML viewer embedded below the Submit-New form (live preview)
and reused on the read-only submission detail screen. T-MP-12 wired its live
re-render but no iter ran the checklist against the widget itself. Doing so now:

| # | Checklist item | Result |
|---|----------------|--------|
| 1 | No RenderFlex overflows | ✅ `SelectableText` soft-wraps; lives inside a scrollable parent — no unbounded Row/Column |
| 2 | Tap targets ≥ 48×48 | ✅ N/A — no interactive elements (read-only) |
| 3 | Tooltip + Semantics on IconButtons | ✅ N/A — no IconButtons |
| 4 | Hard-coded colors → theme | ✅ uses `scheme.surfaceContainerHighest` (panel) + `scheme.onSurface` (text); zero `Colors.*`/`Color(0x…)` |
| 5 | Spacing tokens / no magic numbers | ✅ `EdgeInsets.all(12)` — a multiple of 4; no 13/17/23-style magic |
| 6 | AppBar title doesn't ellipsize | ✅ N/A — widget, no AppBar |
| 7 | Helpful empty state | ✅ empty/blank YAML renders `# (no YAML yet)` rather than a blank box |
| 8 | Loading state | ✅ N/A — synchronous render of a passed-in string |
| 9 | Error state | ✅ N/A — no async/error path |
| 10 | Form fields have labels | ✅ N/A — display-only |
| 11 | Destructive actions confirm | ✅ N/A — no actions |
| 12 | Long text selectable / copyable | ✅ **this is its purpose** — `SelectableText`, so the user can copy the generated YAML |
| 13 | Body padding ≥ 16dp | ✅ N/A at widget level — 12dp internal inset is appropriate for a code panel; the parent screen owns body padding |
| 14 | Use `Card`, don't reinvent with `Container(decoration:)` | ⚠️ uses `Container` + `BoxDecoration(surfaceContainerHighest, radius 8)` — **deliberate exemption**: it's a flat code surface, not a content card. An M3 `Card` would add elevation/shadow that reads wrong for an inline preview. Item 14 explicitly allows this "unless you have a reason." No fix. |

**Verdict:** PASS. No cheap fix warranted; one documented item-14 exemption.

---

## 4. Fresh §3.UX pass — `yaml_form_builder.dart`

Pure serialiser: `CommunityMcpFormData` / `HealthcheckSpec` dataclasses + a
hand-rolled `YamlFormBuilder.build(...)` string emitter. It imports only
`package:flutter/foundation.dart` (for `@immutable`) — **it contains no widgets
and renders nothing**. None of the 14 §3.UX categories apply (they are all
widget/screen properties: overflow, tap targets, tooltips, theme colors, padding,
empty/loading/error states, …).

**Verdict:** N/A — not a UI surface. Correctness of its YAML quoting is covered by
the widget/unit tests, not by a UX checklist.

---

## 5. Cross-PRD §3.UX consistency note

Two of the deferred items recur across both the NAV_OVERHAUL audit
(`2026-05-27-nav-overhaul-ui-audit.md`) and this PRD's catalog audit:

- **Semantic status colors (item-4 exemption).** Green=running / red=down dots
  are intentionally NOT theme-token colors. Both audits keep them and file the
  "make them theme-aware" suggestion as `[low]`. Consistent.
- **Container-styled surfaces (item 14).** The catalog screens' neutral cards are
  filed as `[medium]` "migrate to M3 `Card`." `yaml_preview.dart`'s container is
  an *intentional* exemption (flat code surface) — a different case, documented in
  §3 above so a future reviewer doesn't conflate the two.

No new follow-ups are owed by T-MP-40: the fresh-pass widgets are clean, and the
inline-audit screens already filed their expensive items.

---

## 6. Summary

- **8 surfaces considered**; 6 audited inline (Phases 1–3 tasks T-MP-9/18/24),
  2 given a fresh dedicated pass here (the embedded form widgets).
- **Cheap fixes applied across the PRD (inline):** 6 — catalog Retry button,
  detail SelectableText rows, my-submissions FAB padding + empty-state copy,
  Marionette stale-cap copy trim. (All already committed in their owning iters.)
- **Cheap fixes owed by T-MP-40:** 0 — `yaml_preview.dart` passes; `yaml_form_builder.dart` is non-UI.
- **Expensive items:** all filed under `docs/follow_ups.md` →
  `## POCKETHANDS_MCP_PRIVACY_AND_ISOLATION` (status-dot colors, Container→Card
  restyle, detail-header consistency, Submit-New route Scaffold, admin TabBar
  crowding). T-MP-42 makes the final triage pass over that file.
- **Live emulator screenshots:** DEFERRED to Joseph per the standing E2E policy
  in `.ralph/guardrails.md` and the PRD's "screenshot-DEFERRED" fallback; the
  Joseph-run checklist lands in `2026-05-27-mcp-privacy-joseph-e2e-script.md`
  (T-MP-47).

**AC-Q4 status:** ✅ every Phase 1–3 screen touched by this PRD has passed the
§3.UX cheap-fix audit — fixes applied inline, expensive items deferred to
follow_ups.
