#!/usr/bin/env bash
# read-effort-log.sh — pull the dedicated Claude effort-decision log off the
# Windows 9Router host (B4 patch writes one JSON line per effort request).
#
# The log lives in the LocalSystem profile (the NSSM service runs as LocalSystem):
#   C:\Windows\system32\config\systemprofile\AppData\Roaming\9router\claude-effort.log
# A server-side PowerShell reader (C:\9router-patches\effortlog.ps1) pretty-prints
# and filters it. This wrapper just SSHes in and runs it.
#
# Usage:
#   ./read-effort-log.sh                 # last 40 decisions
#   ./read-effort-log.sh 80              # last 80
#   ./read-effort-log.sh 40 xhigh        # last 40, only effort=xhigh
#   ./read-effort-log.sh 40 "" skipped_mid_tool_loop   # only skipped decisions
#   ./read-effort-log.sh raw             # raw JSON tail (for jq/grep)
#
# Requires: sshpass + the WSL/host password at ~/.config/openhandapp/wsl_password.
set -euo pipefail

HOST="MVRAdmin@100.74.102.102"
PWFILE="$HOME/.config/openhandapp/wsl_password"
[ -f "$PWFILE" ] || { echo "missing $PWFILE" >&2; exit 1; }
PW="$(cat "$PWFILE")"

ssh_run() {
  sshpass -p "$PW" ssh -o StrictHostKeyChecking=no "$HOST" "$@" 2>/dev/null \
    | grep -vE "WARNING:|post-quantum|store now|upgraded|openssh.com/pq" || true
}

if [ "${1:-}" = "raw" ]; then
  # Raw JSON tail — useful for piping into jq locally.
  ssh_run 'powershell -NoProfile -Command "$p=@(\"C:\Windows\system32\config\systemprofile\AppData\Roaming\9router\claude-effort.log\",\"C:\Users\Administrator\AppData\Roaming\9router\claude-effort.log\") | Where-Object { Test-Path $_ } | Select-Object -First 1; if($p){Get-Content $p -Tail 200}else{Write-Output \"not found\"}"'
  exit 0
fi

TAIL="${1:-40}"
EFFORT="${2:-}"
DECISION="${3:-}"
ssh_run "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\9router-patches\\effortlog.ps1 -Tail $TAIL -Effort \"$EFFORT\" -Decision \"$DECISION\""
