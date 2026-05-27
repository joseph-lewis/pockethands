# Marionette catalog row — opt-in-able verification (T-MP-23 / AC-MAR-4)

**Date:** 2026-05-27
**Task:** T-MP-23 — "Update the Flutter catalog screen to show Marionette as an
opt-in-able row (it already does — verify via a screenshot if emulator is
available, else screenshot-DEFERRED)."
**Verdict:** ✅ VERIFIED at code + widget-test level. 📸 Live screenshot
DEFERRED to Joseph (no emulator in the Ralph loop — per the standing E2E policy
in `.ralph/guardrails.md` and the PRD's own "else screenshot-DEFERRED" fallback).

---

## 1. Where the "opt-in-able row" lives

There are two distinct catalog surfaces. Marionette renders correctly on both
with **no special-casing** (satisfies AC-MAR-4: "renders the same chips/cleanup
as every other MCP").

| Surface | File | Role | Marionette row? |
|---|---|---|---|
| **User opt-in screen** | `pockethands/lib/features/settings/global_mcps_screen.dart` | Settings → Global MCPs. One toggle row per catalog entry; flipping ON triggers per-user provisioning. **This is the opt-in-able row.** | ✅ fixed entry |
| **Admin reconciler view** | `pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart` | Admin "Reload catalog" view; lists whatever `*.yml` the server returns. | ✅ generic row (no per-MCP code) |

## 2. Code-level evidence

### 2.1 Opt-in entry (the toggle)
`global_mcps_screen.dart:120-127` — Marionette is the 6th fixed entry in
`kGlobalMcpCatalog`:

```dart
GlobalMcpCatalogEntry(
  name: 'marionette',
  displayName: 'Marionette',
  icon: Icons.phone_android_outlined,
  description: 'Flutter native app testing',
  stores: 'nothing — an Android emulator session',
  serverResource: '~2 GB emulator (max 3 users concurrent)',
),
```

### 2.2 The row renders a real opt-in control
`global_mcps_screen.dart:469-565` — every entry (including marionette) renders
via `_McpToggleTile`: a `Card` keyed `global-mcp-tile-marionette` containing a
`Switch` keyed `global-mcp-toggle-marionette` (`:505-509`), a status dot
(green=active / orange=provisioning / red=failed / gray=off), the description,
"Stores:" and "Server resource:" lines. Toggling ON/OFF runs the standard
opt-in / opt-out flow (`_onToggle`, `:403-443`) — opt-out for marionette is
gated by the `hard_delete_immediate` confirm dialog
(`mcp_optout_confirm_dialog.dart:103-105`). No marionette-specific branch
anywhere — it flows through the same generic code path as the other 5 MCPs.

### 2.3 Admin catalog view is also generic
`mcp_catalog_screen.dart:501-541` — `_EntryTile` renders any server-returned
entry (keyed `mcp-catalog-tile-${entry.name}`, tappable → detail screen) with
the curated `Active/Inactive/Restarting/Disabled` chip. Marionette appears here
once `marionette.yml` is in the reconciler output (validated clean in T-MP-19).

## 3. Test-level evidence (run this iteration)

Existing widget test exercises the marionette row directly:

```
$ flutter test test/global_mcps_screen_test.dart \
    --plain-name "renders all six catalog entries with toggles" --timeout=30s
00:00 +1: All tests passed!
```

`global_mcps_screen_test.dart:324-345` iterates `kGlobalMcpCatalog` (which
includes `marionette`, asserted by the `:314-321` "fixed 6-entry set" test) and
asserts, for every entry: its `displayName` renders **and** a
`global-mcp-toggle-${name}` switch exists — i.e. `global-mcp-toggle-marionette`
is present and toggleable. It also asserts exactly 6 `Switch` widgets render.

## 4. Screenshot — DEFERRED to Joseph

Per `.ralph/guardrails.md` standing rule (Ralph never boots an emulator / never
installs an APK) and the PRD's explicit "else screenshot-DEFERRED" fallback in
T-MP-23, the live emulator screenshot is deferred. Joseph's manual step:

- [ ] Boot the app on an emulator/device, open **Settings → Global MCPs**,
      confirm the **Marionette** row renders with a working toggle + status dot,
      and capture a screenshot for the release notes.

(This checklist item belongs in the Phase-6 Joseph E2E script, T-MP-47.)

## 5. Note for T-MP-24 (UX audit of the Marionette row)

The opt-in row's `serverResource` copy still reads
`'~2 GB emulator (max 3 users concurrent)'` (`global_mcps_screen.dart:126`).
The `max_concurrent_users: 3` software cap was **removed** per the 2026-05-27
Joseph directive (PRD §6, applied to the YAML test in T-MP-9d). The "(max 3
users concurrent)" wording is now stale and contradicts the YAML. Left
unchanged here to keep T-MP-23 narrowly scoped to verification — flagging it as
a finding for **T-MP-24** (UX audit on the Marionette catalog row) to correct
the copy.
