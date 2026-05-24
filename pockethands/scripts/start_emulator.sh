#!/usr/bin/env bash
# pockethands/scripts/start_emulator.sh
#
# Start an Android emulator on the Windows host from WSL2, idempotently, for
# use by the marionette MCP + Pockethands Flutter debug sessions.
#
# Designed to run inside the OpenHandApp Ralph loop (task T-MCP-R5a).
#
# Required environment:
#   ADB_SERVER_SOCKET=tcp:<windows-gateway-ip>:5037
#       (set per `.ralph/docs/wsl-adb-setup.md` §3 — points adb at the
#       Windows-host adb.exe daemon started by `.ralph/docs/wsl-adb-setup.md` §2)
#   PATH must contain `adb` (apt-installed on WSL per the same runbook §1).
#
# Tunables (env overrides):
#   AVD_NAME              — AVD identifier on Windows (default: Medium_Phone_API_35)
#   EMULATOR_EXE_WIN      — Windows path to emulator.exe (default per PRD §90)
#   BOOT_WAIT_TIMEOUT_SEC — max seconds to wait for sys.boot_completed=1 (default 300)
#   BOOT_POLL_INTERVAL_SEC — poll interval while waiting for boot (default 5)
#
# Exit codes:
#   0  — emulator is online and fully booted (sys.boot_completed=1)
#   2  — precondition failure (ADB_SERVER_SOCKET unset or `adb` not on PATH)
#   3  — `cmd.exe` not available (this script is intended for WSL2 → Windows)
#   4  — emulator launched but did not reach boot_completed within timeout
#
# behavior: precondition-check
# behavior: idempotent
# behavior: start-emulator
# behavior: wait-boot-complete

set -euo pipefail

AVD_NAME="${AVD_NAME:-Medium_Phone_API_35}"
EMULATOR_EXE_WIN="${EMULATOR_EXE_WIN:-C:\\Android\\Sdk\\emulator\\emulator.exe}"
BOOT_WAIT_TIMEOUT_SEC="${BOOT_WAIT_TIMEOUT_SEC:-300}"
BOOT_POLL_INTERVAL_SEC="${BOOT_POLL_INTERVAL_SEC:-5}"

log() { printf '[start_emulator] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit "${2:-1}"; }

# --- behavior: precondition-check ---------------------------------------------
# Refuse to run if the WSL→Windows adb bridge env var or `adb` itself is missing.
# Both are set up by `.ralph/docs/wsl-adb-setup.md` (T-MCP-R4a runbook).
if [[ -z "${ADB_SERVER_SOCKET:-}" ]]; then
  die "ADB_SERVER_SOCKET is unset. Export it per .ralph/docs/wsl-adb-setup.md §3, e.g.\n  export ADB_SERVER_SOCKET=tcp:\$(ip route show default | awk '{print \$3}'):5037" 2
fi

if ! command -v adb >/dev/null 2>&1; then
  die "adb not on PATH. Install per .ralph/docs/wsl-adb-setup.md §1 (sudo apt-get install -y adb)." 2
fi

if ! command -v cmd.exe >/dev/null 2>&1; then
  die "cmd.exe not on PATH — this script must run inside WSL2 with Windows interop enabled." 3
fi

log "ADB_SERVER_SOCKET=${ADB_SERVER_SOCKET}"
log "AVD_NAME=${AVD_NAME}"

# --- behavior: idempotent -----------------------------------------------------
# Probe adb devices first; if any emulator-* device is already attached, skip
# the launch and proceed straight to the boot-wait so this script is safe to
# rerun (and to call from `start_emulator.sh && run_flutter_debug.sh` chains).
already_running=0
if adb_output="$(adb devices 2>/dev/null)"; then
  if printf '%s\n' "$adb_output" | awk 'NR>1 && $1 ~ /^emulator-/ && $2 == "device" {found=1} END {exit !found}'; then
    already_running=1
    log "emulator-* device already present in adb devices — skipping launch (idempotent)."
  fi
else
  log "warning: \`adb devices\` failed; treating as no-emulator-running and continuing to launch."
fi

# --- behavior: start-emulator -------------------------------------------------
# Launch the Windows emulator via cmd.exe per PRD §90–91. Detached, headless,
# no audio. `cmd.exe /c start "" ...` returns immediately so the wait-for-boot
# loop below is the actual readiness gate.
if [[ "$already_running" -eq 0 ]]; then
  log "launching emulator on Windows: ${EMULATOR_EXE_WIN} -avd ${AVD_NAME} -no-window -no-audio -gpu swiftshader_indirect"
  # `start ""` gives cmd.exe a (blank) window title so the rest of the line is
  # treated as the command, not the title. Quotes around EMULATOR_EXE_WIN keep
  # spaces in paths safe. The trailing `&` backgrounds the cmd.exe wrapper from
  # WSL's side too, so the script doesn't block on Windows-side spawn.
  cmd.exe /c start "" "${EMULATOR_EXE_WIN}" -avd "${AVD_NAME}" -no-window -no-audio -gpu swiftshader_indirect >/dev/null 2>&1 &
  disown || true
fi

# --- behavior: wait-boot-complete ---------------------------------------------
# Poll `adb shell getprop sys.boot_completed` until it returns "1" or we hit
# the timeout. Also surface adb devices + API level on success for the R5b
# evidence transcript.
log "waiting up to ${BOOT_WAIT_TIMEOUT_SEC}s for sys.boot_completed=1 (poll every ${BOOT_POLL_INTERVAL_SEC}s)"
deadline=$(( $(date +%s) + BOOT_WAIT_TIMEOUT_SEC ))
while :; do
  now=$(date +%s)
  if (( now >= deadline )); then
    log "timeout waiting for emulator boot."
    log "current adb devices:"; adb devices >&2 || true
    exit 4
  fi
  # Capture boot flag; tolerate transient adb failures while emulator comes up.
  boot_flag="$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
  if [[ "$boot_flag" == "1" ]]; then
    api_level="$(adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r' || echo unknown)"
    log "emulator booted (sys.boot_completed=1, ro.build.version.sdk=${api_level})"
    log "adb devices:"; adb devices >&2 || true
    exit 0
  fi
  sleep "${BOOT_POLL_INTERVAL_SEC}"
done
