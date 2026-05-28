# Marionette MCP — Deploy Runbook

> **Joseph runs this**; Ralph only authored it (PRD POCKETHANDS_MCP_PRIVACY_AND_ISOLATION,
> T-MP-21 / AC-MAR-3). Ports: bridge = **8765** (Windows host), marionette container =
> **8930** (WSL), per-user emulator ADB console = **6100–6199** (reconciler-allocated).

## 1. What you'll deploy

Three pieces: (a) the `oh-mcp-marionette` Docker container on WSL (Dart-SDK +
supergateway, built from `pockethands/mcp-catalog/builds/marionette`); (b) the
`windows_bridge` FastAPI service on the **Windows host** (clones AVDs + boots
emulators on demand); (c) one Pixel-6 / API-34 AVD **template**
(`AVD_TEMPLATE_Pixel6API34`) the bridge clones per opt-in user. Capacity is bounded
only by Windows-host RAM (~4 GB per AVD) — no software cap.

## 2. Windows host prereqs

- Windows 11 with **WHPX** enabled (`Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All`, REBOOT).
- JDK 17+ (setup script installs Microsoft OpenJDK 17 if absent).
- Android SDK at `C:\Android\Sdk` with `cmdline-tools\latest\bin\` (sdkmanager.bat, avdmanager.bat) — download "command-line tools only" from developer.android.com/studio.
- SDK packages `platform-tools`, `emulator`, `system-images;android-34;google_apis;x86_64`.
- Python 3.10+ and NSSM.

## 3. Build the AVD template

Run the idempotent setup script from an **elevated** PowerShell — it installs packages,
accepts licenses, creates the template, and pre-boots a `default_boot` snapshot
(cuts per-user first-boot ~90s → ~5s):

```powershell
powershell.exe -ExecutionPolicy Bypass -File windows_bridge\setup_emulator_host.ps1
```

The one command it runs (only if doing it by hand); then `emulator -list-avds` must list it:

```bat
echo no | avdmanager create avd -n AVD_TEMPLATE_Pixel6API34 --device pixel_6 -k "system-images;android-34;google_apis;x86_64" --force
```

## 4. Install the Windows bridge as a service

Generate a bearer token, save it where WSL can read it, then register under NSSM:

```bat
python -c "import secrets; print(secrets.token_urlsafe(32))" > C:\Users\MVRAdmin\.windows-bridge.token
nssm install windows-bridge "C:\Python312\python.exe" "-m" "uvicorn" "windows_bridge.main:app" "--host" "127.0.0.1" "--port" "8765"
nssm set windows-bridge AppDirectory "C:\Users\MVRAdmin\src"
nssm set windows-bridge AppEnvironmentExtra "WINDOWS_BRIDGE_TOKEN=<paste-token>"
nssm start windows-bridge
```

The service binds **127.0.0.1 only**; WSL2 reaches it via mirrored networking.

## 5. WSL side

Add the bridge URL + the SAME token to `~/openhands-app.env`, then restart `openhands-app`:

```bash
echo "WINDOWS_BRIDGE_URL=http://host.docker.internal:8765" >> ~/openhands-app.env
echo "WINDOWS_BRIDGE_TOKEN=$(cat /mnt/c/Users/MVRAdmin/.windows-bridge.token)" >> ~/openhands-app.env
# use the host Tailscale IP (e.g. http://100.74.102.102:8765) if host.docker.internal is unavailable
```

## 6. Smoke test

```bash
TOKEN="$(cat /mnt/c/Users/MVRAdmin/.windows-bridge.token)"
curl -fsS http://host.docker.internal:8765/health                                              # → {"status":"ok"} (no auth)
curl -fsS -H "Authorization: Bearer $TOKEN" http://host.docker.internal:8765/emulator/status   # → {"devices":[]}
docker exec openhands-app bash -c '(echo > /dev/tcp/oh-mcp-marionette/8930) && echo OK'         # → OK (container TCP up)
```

## 7. Opt-in flow (once Phase 4 ships)

With `OH_PER_USER_RECONCILER_ENABLED=1`, a user opts into **Marionette** from the Flutter
MCP Catalog screen. On the next reconciler tick the per-user cat-C action calls the bridge
`/avd/clone` → `/emulator/start` (ADB port from 6100–6199), then `docker run -d` a per-user
`oh-mcp-marionette-<user_safe_id>` container wired to that emulator. Opting out triggers
`hard_delete_immediate`: container removed, AVD + snapshots deleted. No state migration.
