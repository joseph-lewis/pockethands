# WSL → Windows-host ADB bridge — install + setup runbook

> Audience: a Claude session running directly inside WSL on the Windows dev box.
> Goal: from WSL, `adb devices` lists the Android emulator that is running on the Windows host.
>
> This document is the Mac-side deliverable for tracker task **T-MCP-R4a**.
> Tracker task **T-MCP-R4b** is the deferred WSL-side execution of the steps below
> (which a Mac-side iter cannot run — see `.ralph/journal.md` iter-077..084 for the
> "WSL host not SSH-reachable" rationale that forced this Ra/Rb chunking).

---

## Why a "bridge" at all?

WSL2 runs in a lightweight VM whose virtual NIC is *not* on the same loopback as the
Windows host. ADB binds to `127.0.0.1:5037` by default, so a WSL-side `adb` cannot
see the Windows-side daemon — let alone the emulator the daemon brokers. The fix:

1. Install `adb` inside WSL (same major version as the Windows host's `adb.exe`).
2. Start a *shared* ADB daemon on the Windows host that listens on `0.0.0.0:5037`
   (instead of the default loopback-only bind).
3. Point the WSL `adb` client at the Windows host's gateway IP via the
   `ADB_SERVER_SOCKET` env var.
4. Run `adb devices` from WSL and confirm the emulator appears.

**Critical:** the WSL `adb` client version and the Windows `adb.exe` daemon version
**must match** (same major+minor). A version skew causes the daemon to kill itself
and the client to silently fork a fresh local one, which then can't see the
emulator. If `adb version` differs across the two sides, upgrade one of them
before proceeding.

---

## §1 — Install (WSL side)

Run inside WSL:

```bash
sudo apt-get update
sudo apt-get install -y adb
adb version       # record the version string; you'll match it on Windows next
```

If the apt-shipped `adb` is older than the Windows-host `adb.exe`, install the
upstream platform-tools instead:

```bash
cd /tmp
curl -fsSL -o platform-tools.zip \
  https://dl.google.com/android/repository/platform-tools-latest-linux.zip
unzip -q platform-tools.zip -d "$HOME"
echo 'export PATH="$HOME/platform-tools:$PATH"' >> "$HOME/.bashrc"
export PATH="$HOME/platform-tools:$PATH"
adb version       # must now match the Windows side
```

Sanity check that the WSL `adb` runs at all (it will start its own throwaway
daemon at this point — that's fine, we replace it in §3):

```bash
adb start-server
adb devices       # expect empty 'List of devices attached' (no emulator yet)
adb kill-server   # tear it back down before §3
```

---

## §2 — Start the shared ADB daemon (Windows host side)

The Windows-host `adb.exe` lives at:

```
C:\Android\Sdk\platform-tools\adb.exe
```

(adjust the path if the Android SDK was installed elsewhere — `where adb` in
PowerShell will tell you). The daemon must be started with `-a` so it binds on
all interfaces (`0.0.0.0:5037`), not just loopback. Use a foreground
`nodaemon` invocation so you can see startup errors:

```powershell
# In a PowerShell window on Windows. Leave this window open while bridging.
C:\Android\Sdk\platform-tools\adb.exe kill-server
C:\Android\Sdk\platform-tools\adb.exe -a nodaemon server start
```

Expected output (last line):

```
ADB server didn't ACK
* failed to start daemon *
```

…is the FAILURE case (port already bound). If you see lines like:

```
ADB server didn't ACK... no, wait — actually:
* daemon started successfully
```

…then the daemon is up and listening on every interface. Verify from Windows:

```powershell
netstat -ano | findstr :5037
# Expect a LISTENING row whose Local Address is 0.0.0.0:5037 (NOT 127.0.0.1:5037).
```

Optional: punch the Windows Firewall hole only for the WSL vEthernet
adapter (avoid opening 5037 to the LAN):

```powershell
New-NetFirewallRule -DisplayName "ADB from WSL" -Direction Inbound -LocalPort 5037 `
  -Protocol TCP -Action Allow -InterfaceAlias "vEthernet (WSL)"
```

---

## §3 — Point WSL at the Windows daemon (env var bridge)

In WSL, the Windows host's IP-from-our-side is the default-route gateway:

```bash
# Sets ADB_SERVER_SOCKET in the current shell:
export ADB_SERVER_SOCKET=tcp:$(ip route show default | awk '{print $3}'):5037
echo "Bridging to: $ADB_SERVER_SOCKET"
```

Make it permanent for future WSL shells:

```bash
cat >> "$HOME/.bashrc" <<'EOF'

# Bridge WSL adb client to the Windows-host adb daemon (T-MCP-R4 runbook)
export ADB_SERVER_SOCKET=tcp:$(ip route show default | awk '{print $3}'):5037
EOF
```

The `ip route show default | awk '{print $3}'` recipe is recomputed at every
shell start — important, because the WSL gateway IP changes whenever the
Windows host reboots or the WSL VM is restarted. Hardcoding the IP is a known
footgun. Do not paste a literal `172.x.y.1` into `.bashrc`.

---

## §4 — Verify

With the Windows-side daemon from §2 still running and the env var from §3
exported, run inside WSL:

```bash
# Start the emulator on Windows (see T-MCP-R5 once it lands); for this runbook
# we assume it's already running.

adb devices
```

Expected output (the emulator name will differ — `emulator-5554` is the
default first slot):

```
List of devices attached
emulator-5554   device
```

If you instead see:

* `List of devices attached` (empty) — the daemon isn't reaching the
  emulator. From Windows, run `adb.exe devices` directly; if *that's* empty
  too, the emulator isn't actually running. Start it first.
* `error: protocol fault (couldn't read status): Connection reset by peer` —
  version skew between WSL `adb` and Windows `adb.exe`. Revisit §1's upstream
  platform-tools install path.
* `* daemon not running; starting now at tcp:5037 *` followed by an empty
  device list — `ADB_SERVER_SOCKET` is unset or pointed at the wrong IP.
  Re-export and re-run.

Additional acceptance probes (run from WSL after the first probe succeeds):

```bash
adb shell getprop ro.build.version.sdk       # API level, e.g. 35
adb shell getprop ro.product.model           # emulator model name
```

Both should return non-empty values within a second. If they hang or return
empty, the bridge is half-broken — the daemon answers but can't pump device
streams. Restart the Windows-side daemon (§2) and re-verify.

---

## §5 — Teardown

When done bridging, on the Windows side:

```powershell
# In the PowerShell window running the nodaemon server, Ctrl+C to stop.
C:\Android\Sdk\platform-tools\adb.exe kill-server
```

On the WSL side, no teardown is needed — the env var only redirects the
client; there is no WSL-side daemon to kill (we killed the throwaway one at
the end of §1 and never restarted a WSL-local daemon).

---

## Evidence for T-MCP-R4b

When the WSL-side iter executes this runbook, capture a transcript at:

```
.ralph/iterations/wsl-evidence/T-MCP-R4-evidence.md
```

Include, in order:

1. `adb version` output from WSL.
2. `netstat -ano | findstr :5037` output from Windows showing `0.0.0.0:5037`.
3. The `export ADB_SERVER_SOCKET=...` line with the computed value.
4. `adb devices` output showing at least one `device` row.
5. `adb shell getprop ro.build.version.sdk` and `ro.product.model` outputs.

That file is the verification artifact for T-MCP-R4b.
