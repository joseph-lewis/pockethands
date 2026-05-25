# windows-bridge

Tiny FastAPI agent that runs **natively on the Windows host** (NOT inside WSL).
Lets the OpenHands reconciler in WSL drive Android emulators on the Windows
side via a localhost HTTP API.

See `.ralph/prd.md` §9.3 (clone), §9.4 (start), §9.5 (snapshot + stop) for the
why. This README is the operator's view: how to install, how to wire bearer
auth, how to smoke it.

## Endpoints

All endpoints except `/health` require an `Authorization: Bearer <token>`
header. The token is read from the `WINDOWS_BRIDGE_TOKEN` env var on every
request, so rotating it is just an env-var update + service restart.

| Method | Path                 | Body                                       | Notes |
|--------|----------------------|--------------------------------------------|-------|
| GET    | `/health`            | —                                          | No auth. |
| POST   | `/avd/clone`         | `{user_safe_id, template_name?, system_image?, device?}` | Idempotent — returns `cloned: false` if AVD already exists. |
| POST   | `/emulator/start`    | `{avd_name, adb_port}`                     | Headless boot, polls adb until `sys.boot_completed=1`. |
| POST   | `/emulator/stop`     | `{avd_name, adb_port}`                     | `adb emu kill`. |
| POST   | `/emulator/snapshot` | `{avd_name, adb_port}`                     | Saves `default_boot` snapshot. |
| GET    | `/emulator/status`   | —                                          | Lists `emulator-NNNN` devices via `adb devices`. |

### Deviation note vs PRD §9.5

PRD textually shows `{avd_name}` only for `/emulator/stop` and
`/emulator/snapshot`. The actual implementation requires `adb_port` too —
addressing adb needs the `emulator-NNNN` device serial, which embeds the
console port. Accepting both fields keeps the bridge **stateless across
restarts** (no in-memory `avd_name → port` map to lose). The reconciler always
knows both (it allocated them at start time), so the cost is zero on the
caller's side. The PRD intent — "the reconciler tells the bridge which AVD to
act on" — is preserved.

## Install on the Windows host

1. Clone this repo onto the Windows machine (e.g. `C:\Users\MVRAdmin\src\windows_bridge`).
2. Install Python 3.10+ (the SDK install in `setup_emulator_host.ps1` adds 3.12).
3. `py -3.12 -m pip install -r requirements.txt`
4. Generate a bearer token: `python -c "import secrets; print(secrets.token_urlsafe(32))"`
5. Save it to `C:\Users\MVRAdmin\.windows-bridge.token` (chmod 600) AND set
   it as a system env var `WINDOWS_BRIDGE_TOKEN` (so the service inherits it).
6. WSL reads the token from `/mnt/c/Users/MVRAdmin/.windows-bridge.token`
   per PRD §9.3 line "Auth: bearer token shared in a Windows env var".

### Run under NSSM (Windows service)

Per PRD §9.3 — NSSM is already used by `RealtorRoll.exe` in your stack.

```
nssm install windows-bridge "C:\Python312\python.exe" ^
  "-m" "uvicorn" "windows_bridge.main:app" ^
  "--host" "127.0.0.1" "--port" "8765"
nssm set windows-bridge AppDirectory "C:\Users\MVRAdmin\src"
nssm set windows-bridge AppEnvironmentExtra "WINDOWS_BRIDGE_TOKEN=<paste-token>"
nssm set windows-bridge AppStdout "C:\ProgramData\windows-bridge\stdout.log"
nssm set windows-bridge AppStderr "C:\ProgramData\windows-bridge\stderr.log"
nssm start windows-bridge
```

The service binds **localhost only** (`127.0.0.1:8765`). WSL2 reaches it via
mirrored networking, the same path the existing `ms-localhost-as-mvr-assist`
pattern uses (Part 1 §10).

## Smoke tests (curl)

Run from a WSL shell after starting the service. `$TOKEN` reads the shared
secret from the Windows-side file.

```bash
TOKEN="$(cat /mnt/c/Users/MVRAdmin/.windows-bridge.token)"
BASE=http://localhost:8765

# 1. health
curl -fsS "$BASE/health"
# → {"status":"ok"}

# 2. status (will be empty until /emulator/start has been called)
curl -fsS -H "Authorization: Bearer $TOKEN" "$BASE/emulator/status"
# → {"devices":[]}

# 3. clone an AVD for joseph-lewis
curl -fsS -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"user_safe_id":"joseph-lewis"}' \
  "$BASE/avd/clone"
# → {"avd_name":"AVD_joseph-lewis_Pixel6API34","cloned":true}

# 4. start it on adb console port 5554
curl -fsS -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"avd_name":"AVD_joseph-lewis_Pixel6API34","adb_port":5554}' \
  "$BASE/emulator/start"
# → {"avd_name":"AVD_joseph-lewis_Pixel6API34","adb_port":5554,
#    "boot_completed":true,"boot_seconds":<float>}

# 5. snapshot it
curl -fsS -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"avd_name":"AVD_joseph-lewis_Pixel6API34","adb_port":5554}' \
  "$BASE/emulator/snapshot"
# → {"avd_name":"...","adb_port":5554,"snapshot":"default_boot"}

# 6. stop it
curl -fsS -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"avd_name":"AVD_joseph-lewis_Pixel6API34","adb_port":5554}' \
  "$BASE/emulator/stop"
# → {"avd_name":"...","adb_port":5554,"stopped":true}

# 7. auth check (no token)
curl -i "$BASE/emulator/status"
# → HTTP/1.1 401 Unauthorized
#   www-authenticate: Bearer
```

## Tests (Mac dev / CI)

The pytest suite is fully mocked — no adb / emulator.exe / avdmanager.bat
calls — so it runs anywhere Python + FastAPI + httpx are installed:

```bash
.venv-ralph/bin/pip install -r windows_bridge/requirements-dev.txt
.venv-ralph/bin/pytest windows_bridge/tests/ -v
```

Coverage: bearer-auth (401, 503-missing-env, 200-happy), input-validation
(all 6 user_safe_id / template / avd_name / adb_port hostile-input cases
including `..`, `/`, `\`, leading `-`, length cap, bool-port smuggling), the
five endpoints' happy paths + non-zero-rc failure paths, boot-poll timeout,
and the `adb devices` parser including non-emulator-device exclusion.

## Safety notes

- **AVD name format is regex-validated** before being interpolated into any
  shell command argv. Per the T-AP-E5 lesson, `.`, `..`, `/`, `\`, empty
  string and `-leading-hyphen` are rejected on every input path.
- **Bearer compare uses `secrets.compare_digest`** (constant-time).
- **Subprocess is invoked argv-style** (no `shell=True`), so AVD-name
  injection cannot reach a shell parser.
- **The service binds 127.0.0.1 only.** If you ever change this, also
  configure Windows Firewall to deny inbound 8765 from non-Tailscale ranges.

## Hibernation contract (T-AP2-MAR4)

Hibernation is the reconciler's job (PRD §9.5) — it calls `/emulator/snapshot`
then `/emulator/stop` on idle AVDs. The bridge has no idle clock of its own.
Wake-on-call is also the reconciler's job (it starts the emulator + the
container before relaying the inbound request).

## Maintenance

- **Token rotation:** update `WINDOWS_BRIDGE_TOKEN` env on the service AND in
  `/mnt/c/Users/MVRAdmin/.windows-bridge.token` (the WSL-side mirror), then
  `nssm restart windows-bridge`. No code change needed — the token is re-read
  per request.
- **Adding endpoints:** keep the validator-first pattern. Every new path
  parameter must run through `_is_safe_*` BEFORE being interpolated into argv.
- **Python version:** 3.10+ (uses PEP 604 `X | None` annotations).
