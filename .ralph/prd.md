# WSL MCP Completeness Plan — Obsidian, MemPalace, Marionette

> **Goal:** Make ALL MCPs that Ralph (and OpenHands agents) uses on the Mac available on the WSL server host too. This is NOT optional — the server-side Ralph loop needs full MCP parity with the Mac for automated testing, knowledge retrieval, and code review.

## Current State (UPDATED: ALL 5 MCPs installed 2026-05-22)

| MCP | WSL Status | Mac Status | External Dependency |
|---|---|---|---|
| sentinel | ✅ Connected (via Tailscale to Mac Core) | ✅ Connected | Mac Docker running |
| playwright | ✅ Connected (npx local) | ✅ Connected | None |
| obsidian | ✅ Connected (via socat proxy) | ✅ Connected | Mac Obsidian app running |
| mempalace | ✅ Connected (pipx, local palace) | ✅ Connected | None |
| marionette | ✅ Connected (Dart 3.12.0) | ✗ Failed to connect | Windows emulator + Flutter debug app |

> **Note:** Phases M1-M3 installation tasks are COMPLETE. What remains is Phase M3 automation (emulator lifecycle scripts) and Phase M4 integration testing.

## Architecture Decisions

### Obsidian MCP — Tailscale Proxy to Mac's REST API

**Why it works:** The Obsidian MCP server (`obsidian-mcp-server`) connects to Obsidian's Local REST API plugin. The plugin runs inside the Obsidian desktop app on the Mac at `http://localhost:27124`. WSL can reach the Mac at `100.112.195.57` via Tailscale (proven — same path as Sentinel).

**Plan:**
1. Expose Obsidian's Local REST API on the Mac's Tailscale interface (configure the plugin or use a socat/caddy proxy: `socat TCP-LISTEN:27124,bind=100.112.195.57,fork TCP:127.0.0.1:27124`)
2. Install `obsidian-mcp-server` on WSL: `npm i -g obsidian-mcp-server`
3. Register on WSL claude: `claude mcp add obsidian -s user -e OBSIDIAN_API_KEY=<key> -e OBSIDIAN_HOST=http://100.112.195.57:27124 -- npx obsidian-mcp-server@3.2.1`

**Constraint:** Obsidian desktop app must be running on the Mac for the API to be reachable. When the Mac is asleep or Obsidian is closed, this MCP will be unreachable. That's acceptable for an "optional" MCP — Ralph and OpenHands agents can proceed without it.

**API Key:** `5448d35523f9c63f4e1607867c92af511c929260349de2ef48513745a0472b99` (from the Obsidian plugin config)

**Security:** The Tailscale network is private (only your devices). The API key provides an additional auth layer. Port 27124 is only exposed on the Tailscale interface, not publicly.

### MemPalace MCP — Install Natively on WSL

**Why it works:** MemPalace is a Python package (`pipx install mempalace`). It stores its data in a "palace" directory. The palace can be:
- A fresh empty palace (WSL gets its own memory store)
- A shared palace via network mount or rsync from Mac
- The same palace synced via git

**Plan:**
1. Install on WSL: `pip3 install mempalace` (or `pipx install mempalace` if pipx is available)
2. Create a fresh palace at `/home/claude/.mempalace/` (WSL's own memory)
3. Register on WSL claude: `claude mcp add mempalace -s user -- python3 -m mempalace.mcp_server --palace /home/claude/.mempalace`
4. Optionally: mine the OpenHandApp repo into WSL's palace so it has local context

**Data sharing consideration:** The Mac palace and WSL palace will be independent. This is fine — WSL Ralph loops can still search code-local context. Cross-machine palace sync can be added later via a cron rsync over Tailscale if needed.

### Marionette MCP — The Most Complex One

**Why it's challenging:** Marionette needs:
1. A Dart runtime to run the MCP server (`dart run marionette_mcp` or `dart pub global activate marionette_mcp`)
2. A Flutter app running in **debug mode** on an emulator/device
3. Network access to the Flutter app's VM service URI (websocket)

**Architecture on the Windows server:**

```
┌─────────────────────────────────────────────────┐
│ Windows Server 2022 (100.74.102.102)            │
│                                                 │
│  ┌──────────────┐    ┌────────────────────┐     │
│  │ Android      │    │ Flutter App         │     │
│  │ Emulator     │◄───│ (debug mode)        │     │
│  │ (AVD)        │    │ VM service:         │     │
│  │              │    │ ws://127.0.0.1:XXXX │     │
│  └──────────────┘    └────────────────────┘     │
│         ▲                       ▲               │
│         │                       │               │
│  ┌──────┴───────────────────────┴──────────┐    │
│  │ WSL2 Ubuntu 24.04 (claude user)         │    │
│  │                                         │    │
│  │  Dart SDK + marionette_mcp              │    │
│  │  → connects to ws://host.wsl:XXXX       │    │
│  │                                         │    │
│  │  Claude CLI ← uses marionette MCP       │    │
│  └─────────────────────────────────────────┘    │
└─────────────────────────────────────────────────┘
```

**Key insight:** WSL2 can access Windows host ports via the special gateway IP (typically `$(cat /etc/resolv.conf | grep nameserver | awk '{print $2}')` or hardcoded `host.docker.internal` / `172.x.x.1`). The Flutter app's VM service URI on Windows `127.0.0.1:XXXX` is reachable from WSL via this gateway.

**Plan:**
1. Install Dart SDK natively on WSL: `sudo apt-get install -y dart` (from the Dart apt repo)
2. Activate marionette_mcp globally: `dart pub global activate marionette_mcp`
3. Register on WSL claude: `claude mcp add marionette -s user -- dart pub global run marionette_mcp`
4. For testing: start an Android emulator on Windows, launch the Pockethands Flutter app in debug mode, note the VM service URI, connect via marionette

**Emulator lifecycle automation:**
- The emulator can be started headlessly: `C:\Android\Sdk\emulator\emulator.exe -avd Medium_Phone_API_35 -no-window -no-audio -gpu swiftshader_indirect`
- From WSL: `cmd.exe /c "C:\Android\Sdk\emulator\emulator.exe -avd Medium_Phone_API_35 -no-window -no-audio" &`
- ADB from WSL: install adb on WSL, connect to Windows host's adb daemon

**VM Service URI discovery:**
- When Flutter runs in debug mode, it prints the VM service URI to stdout
- Ralph can parse this and pass it to marionette's `connect` tool
- OR: configure a fixed debug port via `--observatory-port=<fixed>`

## §9 Phased Tasks

### Phase M1 — Obsidian MCP on WSL (1-2 hours)

- [ ] T-MCP-O1 — Expose Obsidian REST API on Mac's Tailscale interface. Use a launchd-managed `socat` or configure the plugin directly. Verify: `curl -H "Authorization: Bearer <key>" http://100.112.195.57:27124/` returns 200 from WSL.
- [ ] T-MCP-O2 — Register obsidian MCP on WSL claude with env vars. Verify: `claude mcp list` shows `obsidian: ✓ Connected`. Smoke test: search for a known note.

### Phase M2 — MemPalace MCP on WSL (30 min)

- [ ] T-MCP-M1 — Install mempalace on WSL (`pip3 install mempalace`), create palace dir at `/home/claude/.mempalace/`. Verify: `python3 -m mempalace.mcp_server --help` works.
- [ ] T-MCP-M2 — Register mempalace MCP on WSL claude. Verify: `claude mcp list` shows `mempalace: ✓ Connected`. Mine the OpenHandApp repo into the WSL palace for initial context.

### Phase M3 — Marionette MCP on WSL (3-4 hours, most complex)

- [ ] T-MCP-R1 — Install Dart SDK natively on WSL (apt). Verify: `dart --version` returns non-error.
- [ ] T-MCP-R2 — Activate marionette_mcp globally: `dart pub global activate marionette_mcp`. Verify: `dart pub global run marionette_mcp --help` works.
- [ ] T-MCP-R3 — Register marionette MCP on WSL claude. Verify: `claude mcp list` shows `marionette: ✓ Connected` (note: it will show connected even without a running app — it just means the MCP server process starts).
- [ ] T-MCP-R4 — Install ADB on WSL and configure it to talk to Windows host's adb daemon. Verify: `adb devices` from WSL shows the Windows emulator.
- [ ] T-MCP-R5 — Write `pockethands/scripts/start_emulator.sh` that starts an Android emulator on Windows from WSL (headless, no-audio). Idempotent — skip if already running. Verify: emulator boots, `adb devices` shows it, `adb shell getprop ro.build.version.sdk` returns the API level.
- [ ] T-MCP-R6 — Write `pockethands/scripts/run_flutter_debug.sh` that builds and runs the Pockethands Flutter app on the emulator in debug mode, captures the VM service URI, writes it to `/tmp/marionette_vm_uri.txt`. Verify: app launches on emulator, URI file exists.
- [ ] T-MCP-R7 — End-to-end test: from WSL claude session, connect marionette to the running app using the captured VM URI, run `getScreenDescription`, `tap` a button, `takeScreenshot`. Verify all three succeed.

### Phase M4 — Smoke test + integration (1 hour)

- [ ] T-MCP-INT1 — Run `claude mcp list` on WSL and verify ALL 5 MCPs show ✓ Connected (sentinel, playwright, obsidian, mempalace, marionette). Document any that show as warnings with conditions (e.g., "obsidian requires Mac Obsidian app running").
- [ ] T-MCP-INT2 — Add guardrails to Ralph config documenting the MCP connectivity matrix (which MCPs need external services running, which are fully self-contained).

## §10 Acceptance Criteria

1. `claude mcp list` on WSL shows 5 MCPs registered (sentinel, playwright, obsidian, mempalace, marionette)
2. sentinel → ✓ Connected (always, as long as Mac Docker is running)
3. playwright → ✓ Connected (always, self-contained)
4. obsidian → ✓ Connected (when Mac Obsidian app is running)
5. mempalace → ✓ Connected (always, self-contained with local palace)
6. marionette → ✓ Connected (when emulator + Flutter app running in debug)
7. All MCPs usable from within a Ralph loop running on WSL

## §11 Dependencies

- Mac must be awake with Tailscale connected (for sentinel, obsidian)
- Obsidian desktop app must be running on Mac (for obsidian MCP)
- Android emulator must be running on Windows host (for marionette)
- Flutter app must be in debug mode on emulator (for marionette)
- WSL must have: Node.js ✓, Python3 ✓, Dart SDK (to install), ADB (to install)

## §12 Risk / Fallback

If marionette proves too fragile for headless emulator + WSL networking:
- **Fallback A:** Run marionette MCP on the Windows side and expose as HTTP MCP (stdio↔HTTP bridge)
- **Fallback B:** Use `adb` + custom test scripts instead of marionette (lower-level but works)
- **Fallback C:** Reserve marionette for Mac-side testing only; WSL Ralph uses it via Tailscale proxy to Mac

For obsidian: if the Mac is frequently asleep, consider:
- Running an Obsidian REST API mock with read-only vault data on WSL
- Or syncing the vault to WSL and running obsidian-mcp-server directly against local files
