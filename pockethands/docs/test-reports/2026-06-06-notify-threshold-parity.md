# Notify-threshold cross-device parity (PRD "Finish the Polish" T-P6)

**Date:** 2026-06-06
**Tracker item:** "The notify threshold can be changed from the app OR the CLI and
propagates (server source of truth; reflects on the other surface + linked devices)."
**Scope:** wiring + verification only — no new subsystem (PRD §1B, T-P6). The
`min_duration_seconds` setting, both client surfaces, and the server endpoint
already exist; this task pins the cross-surface parity with tests and documents
the one manual cross-device check that is the user's job after ship.

## Single source of truth

Both surfaces read/write the **same** server endpoint with the server as the
authority — there is no client-to-client path, so propagation is automatic:

| Surface | Write | Read | Endpoint |
|---|---|---|---|
| Flutter app | `NotifySettingsController.setMinDurationSeconds` → `PUT` partial `{min_duration_seconds}` | `refresh()` adopts the server merged blob | `PUT/GET /api/v1/notify/settings` (`notify_settings_service.dart`) |
| `@trygocode/notify` CLI | `gocode config set min_duration_seconds <n>` → `PUT` `{min_duration_seconds: n}` | `gocode config get` prints the server merged blob | `PUT/GET /api/v1/notify/settings` (`config.ts` `SETTINGS_PATH`) |

Because both PUT a minimal leaf diff to the same path and re-read the merged blob
from the server, a change on either surface is visible to the other on its next
load, and to linked devices on their next settings refresh / push.

## Automated coverage (green)

**CLI** (`tools/gocode-notify/test/` — `node --test`, 330 pass):
- `config.test.ts` → `cmdConfig set min_duration_seconds: PUTs the notify threshold
  to the app's endpoint` — asserts verb `PUT`, URL `…/api/v1/notify/settings`, body
  exactly `{min_duration_seconds: 120}`, and the value re-cached.
- `config.test.ts` → `cmdConfig get: reflects a min_duration_seconds changed on the
  other surface` — server returns `300`, `config get` surfaces `300` (propagation).
- `settings.test.ts` → coercion/validation of `min_duration_seconds` (`0` ok,
  negatives + non-numeric rejected).

**App** (`pockethands/test/features/settings/notify/`):
- `notify_settings_controller_test.dart` → `refresh` "adopts the server merged blob"
  (an externally-changed threshold reflects on next load) and `setMinDurationSeconds`
  sends the minimal `{min_duration_seconds}` diff (clamps negatives to 0).
- `notify_settings_controller_cache_test.dart` → cold/warm/global scope all adopt the
  server's `minDurationSeconds` (here `42`) on fetch.

## Manual cross-device check (USER, after ship — out of Ralph scope per PRD §6)

One round-trip proves end-to-end propagation across real devices:

1. On a paired machine: `gocode config set min_duration_seconds 180`
   → expect `✓` and `gocode config get` shows `min_duration_seconds: 180`.
2. In the app (signed into the same account): open **Settings → Notify**, pull to
   refresh → the "Only notify after…" threshold should read **3 minutes (180s)**.
3. Reverse: change the threshold in the app, then run `gocode config get` on the
   machine → it should report the app's new value.
4. (Optional) On a second linked device, refresh Notify settings → same value.

If any step disagrees, the server is the source of truth — re-pull on the stale
surface; a persistent mismatch is a server-side notify-settings bug, not a client one.
