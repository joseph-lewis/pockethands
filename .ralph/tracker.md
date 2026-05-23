# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] T-MCP-O1 — Expose Obsidian REST API on Mac's Tailscale interface. Use a launchd-managed `socat` or configure the plugin directly. Verify: `curl -H "Authorization: Bearer <key>" http://100.112.195.57:27124/` returns 200 from WSL.
- [ ] T-MCP-O2 — Register obsidian MCP on WSL claude with env vars. Verify: `claude mcp list` shows `obsidian: ✓ Connected`. Smoke test: search for a known note.
- [ ] T-MCP-M1 — Install mempalace on WSL (`pip3 install mempalace`), create palace dir at `/home/claude/.mempalace/`. Verify: `python3 -m mempalace.mcp_server --help` works.
- [ ] T-MCP-M2 — Register mempalace MCP on WSL claude. Verify: `claude mcp list` shows `mempalace: ✓ Connected`. Mine the OpenHandApp repo into the WSL palace for initial context.
- [ ] T-MCP-R1 — Install Dart SDK natively on WSL (apt). Verify: `dart --version` returns non-error.
- [ ] T-MCP-R2 — Activate marionette_mcp globally: `dart pub global activate marionette_mcp`. Verify: `dart pub global run marionette_mcp --help` works.
- [ ] T-MCP-R3 — Register marionette MCP on WSL claude. Verify: `claude mcp list` shows `marionette: ✓ Connected` (note: it will show connected even without a running app — it just means the MCP server process starts).
- [ ] T-MCP-R4 — Install ADB on WSL and configure it to talk to Windows host's adb daemon. Verify: `adb devices` from WSL shows the Windows emulator.
- [ ] T-MCP-R5 — Write `pockethands/scripts/start_emulator.sh` that starts an Android emulator on Windows from WSL (headless, no-audio). Idempotent — skip if already running. Verify: emulator boots, `adb devices` shows it, `adb shell getprop ro.build.version.sdk` returns the API level.
- [ ] T-MCP-R6 — Write `pockethands/scripts/run_flutter_debug.sh` that builds and runs the Pockethands Flutter app on the emulator in debug mode, captures the VM service URI, writes it to `/tmp/marionette_vm_uri.txt`. Verify: app launches on emulator, URI file exists.
- [ ] T-MCP-R7 — End-to-end test: from WSL claude session, connect marionette to the running app using the captured VM URI, run `getScreenDescription`, `tap` a button, `takeScreenshot`. Verify all three succeed.
- [ ] T-MCP-INT1 — Run `claude mcp list` on WSL and verify ALL 5 MCPs show ✓ Connected (sentinel, playwright, obsidian, mempalace, marionette). Document any that show as warnings with conditions (e.g., "obsidian requires Mac Obsidian app running").
- [ ] T-MCP-INT2 — Add guardrails to Ralph config documenting the MCP connectivity matrix (which MCPs need external services running, which are fully self-contained).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
