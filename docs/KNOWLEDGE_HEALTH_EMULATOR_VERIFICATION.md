---
tags: [project-doc, pockethands, knowledge-health, ui, emulator, post-deploy-verification]
date: 2026-05-27
status: complete
---

# Knowledge Health — Post-Deploy Emulator Verification

## Summary

Confirmed the `POCKETHANDS_KNOWLEDGE_HEALTH_FIX.md` deploy works end-to-end after rebuilding the Flutter client on the emulator. The previous "still shows red" complaint was caused by an out-of-date APK from 07:12 NZST being installed while the v2 Flutter changes (iter-008 / iter-009) only landed at 10:20 + 10:31 NZST. A fresh `flutter build apk --debug` and `adb install -r` immediately resolved the visual.

## What Changed (verified on emulator-5554)

**Before rebuild (user's screenshot, APK built 07:12):**
- Obsidian card: 🔴 RED "unreachable", vault < 0.1 MB, last write unknown, 0 backups
- MemPalace card: 🟡 yellow "5.5d ago", 2.2k drawers, 22.3 MB

**After rebuild (16:44 NZST APK):**
- Obsidian card: 🟢 GREEN with **`local-only`** chip. Explanatory body text: *"Obsidian vault lives on your Mac (not on the OpenHands server). Use the Mac launchd job + obsidian-sync to keep your local copy fresh; the server intentionally does not mirror it."* with italic justification *"This is intentional — your vault never leaves your Mac."* Info `(i)` icon next to the name.
- MemPalace card: 🟡 yellow with dedicated **`stale`** chip, 2.2k drawers · 22.3 MB · last mine 5 days ago. Tip line: "stale: last mine 131.8 hours ago". Info icon next to the name.

All v2 contract fields are now rendering correctly per the chip-color matrix from T-KH-F2.

## Architecture / Design Decisions

**Root cause of the apparent regression:** Pure client-server build-skew. The server was on `pockethands-openhands:e3d9abf-patches-v21` returning `schema_version: 2` and `obsidian.mode: local_only` correctly, but the emulator-installed APK was from the morning's debug session and predated the v2 Flutter model changes by ~3 hours. The old client tried to render `vault_size_mb` (which is `null` in `local_only` mode) and `obsidian_app_reachable` (also `null`) → fell through to "unreachable" defaults.

**Why this matters going forward:** Whenever a knowledge-health server response contract changes, BOTH the server image AND the emulator APK have to be updated together. The current dev loop (Ralph commits → user rebuilds APK manually) creates exactly this kind of skew window. A FOLLOW-UP candidate: have Ralph trigger a Flutter rebuild + adb install at the end of any iter that touches `lib/features/settings/knowledge_health/`.

## Outstanding observations (NOT bugs)

1. **MemPalace yellow `stale`** — by design. The legend at the top of the screen explicitly states "Yellow: 36–168 h stale or no backups." The DB has 2,203 drawers and is readable + writable via the MCP server; it's just been 131.8 h since the last successful mine.
   - Root cause: `/Users/bigsms/.mempalace/logs/launchd.out.log` shows the local mine job (`com.bigsms.mempalace-mine`) has been ABORTING every night at 03:15 since 2026-05-16 with `SKIP: mempalace.mcp_server is running (Cursor is probably open). Refusing to mine -- concurrent writers corrupt the palace.` The defensive lock is correct (SQLite-level concurrent writers WOULD corrupt the DB), but it makes the schedule useless because Cursor is essentially always running.
   - The remote-mine job (`com.bigsms.mempalace-remote-mine.plist`, calls `mempalace-remote-mine.sh`) successfully mines the WSL mirror — but that mirror is itself stale (the WSL mirror sync is also a separate ad-hoc job).
   - User chose `leave_as_is` on 2026-05-27. MemPalace MCP read/write are fully functional today; only the embedding-staleness indicator is yellow.
   - Future PRD candidate: refactor the mempalace mine lock to per-wing granularity so it can mine wings the MCP server isn't actively writing to.

2. **No back button on Knowledge Store Health screen** — this is a SYSTEMIC nav issue, not a Knowledge Health bug. The screen is reached via `context.goNamed(KnowledgeHealthScreen.routeName)` from `home_screen.dart:190`, which uses `go` semantics that REPLACE the route stack rather than push onto it. `canPop()` returns false, so the AppBar doesn't render a back button even though it would normally do so by default. Same issue affects ~10 other settings-style screens reached from the Home AppBar icons.
   - **Addressed in:** new `POCKETHANDS_NAV_OVERHAUL.md` PRD, queued to Ralph 2026-05-27.

## Key Files

- `/Users/bigsms/src/Projects/OpenHandApp/pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart` — v2 rendering (733 lines, includes chip-color matrix, info dialogs)
- `/Users/bigsms/src/Projects/OpenHandApp/pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart` — v2 response model (372 lines, tolerant v1 parse)
- `/Users/bigsms/src/Projects/OpenHandApp/pockethands/lib/features/settings/knowledge_health/knowledge_health_strings.dart` — info-dialog copy (69 lines)
- `~/Library/LaunchAgents/com.bigsms.mempalace-mine.plist` — Mac-side mempalace mine job (currently no-op due to MCP-server lock)
- `~/Library/LaunchAgents/com.bigsms.mempalace-remote-mine.plist` — remote (WSL) mempalace mine job (works against stale mirror)
- `~/.mempalace/logs/launchd.out.log` — proof of the SKIP pattern

## Testing / Verification

```bash
# Server-side smoke (in container)
JWT=$(docker exec openhands-app python3 -c "import jwt,time,os; print(jwt.encode({'sub':'github:42229769','iat':int(time.time()),'exp':int(time.time())+600}, os.environ['OPENHANDS_JWT_SECRET'], algorithm='HS256'))")
docker exec openhands-app curl -sS -H "Authorization: Bearer $JWT" http://127.0.0.1:3000/api/v1/admin/knowledge-health

# Returns:
#   schema_version: 2
#   obsidian.mode: local_only
#   obsidian.reachable: true
#   mempalace.drawer_count: 2203
#   mempalace.warning: "stale: last mine 131.7 hours ago"
```

```bash
# Client-side
cd ~/src/Projects/OpenHandApp/pockethands
flutter build apk --debug --target-platform android-x64,android-arm64
adb -s emulator-5554 install -r build/app/outputs/flutter-apk/app-debug.apk
adb -s emulator-5554 shell monkey -p com.jeltechsolutions.pockethands -c android.intent.category.LAUNCHER 1
# Tap shield icon (5th from right) in home AppBar
# Verify: Obsidian = green local-only, MemPalace = yellow stale
```

## Dependencies / Side Effects

- This deploy depends on the docker image `pockethands-openhands:e3d9abf-patches-v21` being live on WSL. Verified via `docker exec openhands-app env | grep POCKETHANDS_IMAGE`.
- The env file `~/openhands-app.env` on WSL must contain `OH_OBSIDIAN_MODE=local_only`, `OH_OBSIDIAN_VAULT_PATH=/Users/bigsms/src/Obsidian/JoeDefault`, `OH_MEMPALACE_DB_PATH=/home/claude/openhands-mcp/mempalace-data/chroma.sqlite3`, `OH_MEMPALACE_PALACE_PATH=/Users/bigsms/.mempalace`. NOTE: the OH_* env vars are currently NOT passed through to the container (`docker exec ... env | grep OH_` returns nothing) — the server code defaults to `local_only` when `OH_OBSIDIAN_MODE` is unset, which is why the response is correct anyway. If the server ever changes the default, the env vars will need to be wired into the docker-compose / systemd unit explicitly. Filed as follow-up below.
- Client rebuild is needed whenever any file under `lib/features/settings/knowledge_health/` changes. APK from before 2026-05-27 10:31 will not render v2 correctly.

## Follow-ups

1. **Wire OH_* env vars into the openhands-app container env** — currently they're set in `~/openhands-app.env` but the systemd unit / docker-compose isn't passing them through. The server's `local_only` default saves us today but this is a latent bug.
2. **MemPalace per-wing locking** — replace the global "MCP server is running, skip" lock with per-wing locks so the nightly mine can refresh wings the MCP isn't actively writing to.
3. **Auto-rebuild Flutter after knowledge_health changes** — Ralph guardrail to avoid client-server skew like the one observed today.
