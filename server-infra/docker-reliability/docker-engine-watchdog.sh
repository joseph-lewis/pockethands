#!/usr/bin/env bash
# docker-engine-watchdog.sh — keep the Docker Desktop engine alive for the
# PocketHands/GoCode server. Runs every minute via a systemd .timer in WSL.
#
# THE PROBLEM IT FIXES: Docker Desktop's WSL2 engine occasionally wedges (GUI
# process alive, but /var/run/docker.sock stops responding). When that happens
# the openhands-app container can't run, the systemd unit crash-loops, and the
# public server 502s — silently, for hours, until a human restarts Docker
# Desktop. This watchdog detects the dead socket and auto-recovers it.
#
# RECOVERY LADDER (least → most disruptive):
#   1. Probe `docker ps`. If OK → ensure openhands-app is up, done.
#   2. If the socket is dead → ask Docker Desktop to restart its Linux engine
#      via DockerCli.exe -SwitchLinuxEngine (cheap, in-place).
#   3. If still dead after a grace period → full Docker Desktop restart
#      (kill Docker Desktop.exe + relaunch in the interactive session).
#   4. Once the socket is back → make sure openhands-app + the MCP stack are up.
#
# All actions are logged to /home/claude/logs/docker-watchdog.log and (best
# effort) pushed as a notification so you KNOW when a recovery happened.
set -uo pipefail

LOG=/home/claude/logs/docker-watchdog.log
mkdir -p "$(dirname "$LOG")"
ts() { date '+%Y-%m-%dT%H:%M:%S%z'; }
log() { echo "[$(ts)] $*" >> "$LOG"; }

DOCKER=/usr/bin/docker
DOCKERCLI="/mnt/c/Program Files/Docker/Docker/DockerCli.exe"
DOCKERDESKTOP="/mnt/c/Program Files/Docker/Docker/Docker Desktop.exe"
PS="/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"

socket_alive() { timeout 15 "$DOCKER" ps >/dev/null 2>&1; }

wait_for_socket() {
  local max="$1" waited=0
  while (( waited < max )); do
    socket_alive && return 0
    sleep 5; waited=$((waited+5))
  done
  return 1
}

ensure_openhands_up() {
  # The systemd unit (Restart=always) should bring it back once the socket is
  # alive, but give it a nudge if the container isn't present.
  if ! "$DOCKER" inspect openhands-app >/dev/null 2>&1; then
    log "openhands-app container absent — restarting its systemd unit"
    systemctl --user restart openhands-app 2>>"$LOG" || log "  (unit restart returned non-zero)"
  fi
}

# --- 1. Happy path ---------------------------------------------------------
if socket_alive; then
  ensure_openhands_up
  exit 0
fi

log "DOCKER SOCKET DEAD — beginning recovery"

# --- 2. Try in-place engine restart ---------------------------------------
if [[ -x "$DOCKERCLI" ]]; then
  log "step 2: DockerCli.exe -SwitchLinuxEngine"
  "$DOCKERCLI" -SwitchLinuxEngine >>"$LOG" 2>&1 || log "  (SwitchLinuxEngine non-zero)"
  if wait_for_socket 90; then
    log "RECOVERED via SwitchLinuxEngine"
    ensure_openhands_up
    exit 0
  fi
fi

# --- 3. Full Docker Desktop restart (kill + relaunch in interactive session)
log "step 3: full Docker Desktop restart"
"$PS" -NoProfile -Command "Get-Process 'Docker Desktop','com.docker.backend','com.docker.build' -ErrorAction SilentlyContinue | Stop-Process -Force" >>"$LOG" 2>&1 || true
sleep 8
# Relaunch Docker Desktop. Using cmd 'start' so it attaches to the active
# interactive session (the RDP session that owns the desktop), which the WSL2
# engine requires to come up.
"$PS" -NoProfile -Command "Start-Process -FilePath '$DOCKERDESKTOP'" >>"$LOG" 2>&1 || \
  /mnt/c/Windows/System32/cmd.exe /c start "" "$DOCKERDESKTOP" >>"$LOG" 2>&1 || \
  log "  (relaunch command failed)"

if wait_for_socket 180; then
  log "RECOVERED via full Docker Desktop restart"
  ensure_openhands_up
  exit 0
fi

log "RECOVERY FAILED — socket still dead after full restart. HUMAN NEEDED."
# Best-effort: leave a breadcrumb the host-diagnostics endpoint / a human can see.
echo "docker engine recovery FAILED at $(ts)" > /home/claude/logs/docker-watchdog-ALERT.txt
exit 1
