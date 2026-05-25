#!/usr/bin/env bash
# install_systemd_unit.sh — Deploy the Ralph supervisor systemd unit to the
# WSL Ralph host (per PRD §5.4, §9 Phase J, T-RP-J9). Idempotent — re-running
# is safe and a no-op-ish re-extract.
#
# What this does, end-to-end on WSL (Ubuntu-24.04 under WSL2 systemd):
#   1. Verify systemd is PID 1 (else emit a clear "WSL reboot required"
#      message — the [boot] systemd=true flag in /etc/wsl.conf only takes
#      effect after `wsl --shutdown` from the Windows host).
#   2. Ensure /home/claude/openhands-ralph/logs/ exists (the unit appends
#      stdout/stderr there).
#   3. Copy three artefacts to /opt/ralph-supervisor/  (root-owned, 0755):
#        - ralph_supervisor.py   (the supervisor module, copied verbatim
#          from .pockethands-patches/v0/openhands/server/services/)
#        - launcher.py           (the systemd entry-point, copied from
#          pockethands/systemd/ralph_supervisor_launcher.py)
#        - halt_statuses.txt     (the shared HALT list, copied from
#          pockethands/ralph/halt_statuses.txt)
#   4. Copy ralph-supervisor.service to /etc/systemd/system/
#   5. systemctl daemon-reload
#   6. systemctl enable --now ralph-supervisor
#   7. Verify:
#        - `systemctl is-active`  → active
#        - `systemctl is-enabled` → enabled
#        - the Unix socket file exists at the configured path
#        - one round-trip {"op": "refresh"} returns ok=true (real-protocol
#          check, not just a `ls` on the socket inode)
#
# SSH bridge (defaults — overridable via env, same shape as install_ralph_bin.sh):
#   sshpass -p $(cat ~/.config/openhandapp/wsl_password) \
#     ssh MVRAdmin@100.74.102.102 \
#     'wsl -d Ubuntu-24.04 --user claude -- bash -c "echo <b64>|base64 -d|bash"'
#
# Exit codes:
#   0  — unit installed, started, enabled, socket round-trip OK
#   1  — preflight failed (missing local source files; no SSH; systemd not PID 1)
#   2  — copy failed
#   3  — daemon-reload / enable / start failed
#   4  — verify failed (active/enabled false, or socket round-trip failed)

set -euo pipefail

# -------- configuration (env-overridable) --------
SSH_USER="${RALPH_INSTALL_SSH_USER:-MVRAdmin}"
SSH_HOST="${RALPH_INSTALL_SSH_HOST:-100.74.102.102}"
WSL_DISTRO="${RALPH_INSTALL_WSL_DISTRO:-Ubuntu-24.04}"
WSL_USER="${RALPH_INSTALL_WSL_USER:-claude}"
SSH_PASS_FILE="${RALPH_INSTALL_PASS_FILE:-$HOME/.config/openhandapp/wsl_password}"

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC_UNIT="${REPO_ROOT}/pockethands/systemd/ralph-supervisor.service"
SRC_LAUNCHER="${REPO_ROOT}/pockethands/systemd/ralph_supervisor_launcher.py"
SRC_SUPERVISOR="${REPO_ROOT}/.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py"
SRC_HALT="${REPO_ROOT}/pockethands/ralph/halt_statuses.txt"

WSL_LIB_DIR='/opt/ralph-supervisor'
WSL_UNIT_PATH='/etc/systemd/system/ralph-supervisor.service'
WSL_SOCKET='/run/ralph-supervisor/supervisor.sock'

# -------- helpers --------
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit "${2:-1}"; }
say() { printf '\033[1;32m●\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33m!\033[0m %s\n' "$*" >&2; }

# Run a multi-line shell program on the WSL host as $WSL_USER inside $WSL_DISTRO.
# Same base64-piped pattern as install_ralph_bin.sh — avoids Windows ssh quoting hell.
wsl_run() {
  local remote_program="$1"
  local b64
  b64="$(printf '%s' "$remote_program" | base64 | tr -d '\n')"
  if [[ -f "$SSH_PASS_FILE" ]]; then
    sshpass -p "$(cat "$SSH_PASS_FILE")" \
      ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
      "${SSH_USER}@${SSH_HOST}" \
      "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"echo ${b64} | base64 -d | bash\""
  else
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
      "${SSH_USER}@${SSH_HOST}" \
      "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"echo ${b64} | base64 -d | bash\""
  fi
}

# Push one local file to a WSL absolute path. Uses the same trick
# install_ralph_bin.sh uses for big payloads: pipe base64 into ssh's STDIN
# and the remote shell does `cat > /tmp/...` — keeps the command line tiny
# regardless of file size (Windows OpenSSH caps argv length around 8KB).
# Two stages so failures are distinguishable: (a) stream into a /tmp tempfile
# on WSL, then (b) sudo install into the final path with the requested mode.
# Avoids scp (Windows host has no /tmp staging surface).
wsl_install_file() {
  local local_path="$1"
  local remote_path="$2"
  local mode="$3"
  [[ -f "$local_path" ]] || die "missing local file: $local_path"

  local leaf tmp_b64 tmp_bin stage_b64
  leaf="$(basename "$remote_path")"
  tmp_b64="/tmp/ralph-systemd-install-${leaf}.b64.$$"
  tmp_bin="/tmp/ralph-systemd-install-${leaf}.$$"

  # Stage the b64 locally so we can stream it into ssh's stdin.
  stage_b64="$(mktemp -t ralph-systemd-install.XXXXXX)"
  base64 < "$local_path" > "$stage_b64"

  local stream_program decode_program
  stream_program="cat > ${tmp_b64}"
  decode_program=$(cat <<REMOTE_EOF
set -e
base64 -d ${tmp_b64} > ${tmp_bin}
sudo install -m ${mode} -o root -g root ${tmp_bin} ${remote_path}
rm -f ${tmp_b64} ${tmp_bin}
REMOTE_EOF
)

  # Stage 1: stream b64 into WSL via stdin
  if [[ -f "$SSH_PASS_FILE" ]]; then
    sshpass -p "$(cat "$SSH_PASS_FILE")" \
      ssh -o StrictHostKeyChecking=no -o ConnectTimeout=60 \
      "${SSH_USER}@${SSH_HOST}" \
      "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"${stream_program}\"" \
      < "$stage_b64" \
      || { rm -f "$stage_b64"; die "stream of $local_path → ${tmp_b64} failed" 2; }
  else
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=60 \
      "${SSH_USER}@${SSH_HOST}" \
      "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"${stream_program}\"" \
      < "$stage_b64" \
      || { rm -f "$stage_b64"; die "stream of $local_path → ${tmp_b64} failed" 2; }
  fi
  rm -f "$stage_b64"

  # Stage 2: decode + sudo install on WSL
  wsl_run "$decode_program" \
    || die "decode/install of $local_path → $remote_path failed" 2
}

# -------- preflight: local source --------
say "Preflight — local source files"
[[ -f "$SRC_UNIT" ]] || die "missing $SRC_UNIT"
[[ -f "$SRC_LAUNCHER" ]] || die "missing $SRC_LAUNCHER"
[[ -f "$SRC_SUPERVISOR" ]] || die "missing $SRC_SUPERVISOR"
[[ -f "$SRC_HALT" ]] || die "missing $SRC_HALT"
command -v sshpass >/dev/null || warn "sshpass not on PATH; SSH will need keys"

# Quick local syntax check on the launcher — catches typos before push.
python3 -c "import ast, sys; ast.parse(open('${SRC_LAUNCHER}').read())" \
  || die "syntax error in ${SRC_LAUNCHER}"
python3 -c "import ast, sys; ast.parse(open('${SRC_SUPERVISOR}').read())" \
  || die "syntax error in ${SRC_SUPERVISOR}"

# -------- preflight: WSL systemd --------
say "Preflight — WSL host (${SSH_USER}@${SSH_HOST} → ${WSL_DISTRO} as ${WSL_USER})"
PREFLIGHT_OUT="$(wsl_run '
set -e
echo INIT=$(ps -p 1 -o comm=)
echo PY=$(/usr/bin/python3 --version 2>&1)
echo SUDO=$(sudo -n true 2>/dev/null && echo PWLESS || echo NEEDS_PW)
echo OPENHANDS_RALPH=$(test -d /home/claude/openhands-ralph && echo YES || echo NO)
echo WSLCONF=$(grep -q "systemd=true" /etc/wsl.conf 2>/dev/null && echo YES || echo NO)
')" || die "WSL preflight SSH failed"
echo "$PREFLIGHT_OUT"

INIT_COMM="$(echo "$PREFLIGHT_OUT" | awk -F= '/^INIT=/{print $2}')"
SUDO_STATE="$(echo "$PREFLIGHT_OUT" | awk -F= '/^SUDO=/{print $2}')"
OH_RALPH="$(echo "$PREFLIGHT_OUT" | awk -F= '/^OPENHANDS_RALPH=/{print $2}')"
WSLCONF_OK="$(echo "$PREFLIGHT_OUT" | awk -F= '/^WSLCONF=/{print $2}')"

if [[ "$INIT_COMM" != "systemd" ]]; then
  die "PID 1 on WSL is '${INIT_COMM}', not systemd. systemd-on-WSL2 requires '[boot] systemd=true' in /etc/wsl.conf AND a one-time \`wsl --shutdown\` from the Windows host. /etc/wsl.conf has systemd=true: ${WSLCONF_OK}. Run \`wsl --shutdown\` in PowerShell on the Windows host, then re-launch a WSL session, then re-run this script."
fi
if [[ "$SUDO_STATE" != "PWLESS" ]]; then
  die "sudo on WSL requires a password for user ${WSL_USER}; the unit-install needs passwordless sudo. Add '${WSL_USER} ALL=(ALL) NOPASSWD: ALL' to /etc/sudoers.d/${WSL_USER} (run as root via Windows host: \`wsl -d ${WSL_DISTRO} --user root -- bash -c '...'\`)."
fi
if [[ "$OH_RALPH" != "YES" ]]; then
  die "/home/claude/openhands-ralph missing on WSL — run pockethands/scripts/install_ralph_bin.sh first (T-RP-J2)."
fi

# -------- ensure logs dir exists (user-writable) --------
say "Ensuring /home/claude/openhands-ralph/logs exists"
wsl_run 'mkdir -p /home/claude/openhands-ralph/logs && chmod 0755 /home/claude/openhands-ralph/logs'

# -------- create /opt/ralph-supervisor --------
say "Creating ${WSL_LIB_DIR}/ (root-owned)"
wsl_run "sudo mkdir -p '${WSL_LIB_DIR}' && sudo chmod 0755 '${WSL_LIB_DIR}'"

# -------- push artefacts --------
say "Installing ${WSL_LIB_DIR}/ralph_supervisor.py"
wsl_install_file "$SRC_SUPERVISOR" "${WSL_LIB_DIR}/ralph_supervisor.py" 0644

say "Installing ${WSL_LIB_DIR}/launcher.py"
wsl_install_file "$SRC_LAUNCHER" "${WSL_LIB_DIR}/launcher.py" 0755

say "Installing ${WSL_LIB_DIR}/halt_statuses.txt"
wsl_install_file "$SRC_HALT" "${WSL_LIB_DIR}/halt_statuses.txt" 0644

say "Installing ${WSL_UNIT_PATH}"
wsl_install_file "$SRC_UNIT" "${WSL_UNIT_PATH}" 0644

# -------- daemon-reload + enable + start --------
say "systemctl daemon-reload + enable --now ralph-supervisor"
wsl_run '
set -e
sudo systemctl daemon-reload
sudo systemctl enable --now ralph-supervisor.service
# Give the unit a beat to actually open the socket.
for i in 1 2 3 4 5 6 7 8 9 10; do
  test -S /run/ralph-supervisor/supervisor.sock && break
  sleep 0.5
done
' || die "systemctl daemon-reload / enable --now failed" 3

# -------- verify --------
say "Verifying — systemctl status, is-active, is-enabled, socket round-trip"
VERIFY_OUT="$(wsl_run "
set -e
echo IS_ACTIVE=\$(sudo systemctl is-active ralph-supervisor.service 2>&1)
echo IS_ENABLED=\$(sudo systemctl is-enabled ralph-supervisor.service 2>&1)
echo SOCK_EXISTS=\$(test -S '${WSL_SOCKET}' && echo YES || echo NO)
echo SOCK_OWNER=\$(stat -c '%U:%G %a' '${WSL_SOCKET}' 2>/dev/null || echo MISSING)
# Real-protocol round-trip — proves the asyncio server is actually listening
# and the dispatch loop is reachable (not just an inode on disk).
ROUND_TRIP=\$(/usr/bin/python3 - <<'PY' 2>&1
import asyncio, json
SOCK='${WSL_SOCKET}'
async def main():
    r,w = await asyncio.wait_for(asyncio.open_unix_connection(SOCK), timeout=5)
    w.write((json.dumps({'op': 'refresh'}) + '\n').encode())
    await w.drain()
    line = await asyncio.wait_for(r.readline(), timeout=5)
    w.close()
    print(line.decode().strip())
asyncio.run(main())
PY
)
echo \"ROUND_TRIP=\${ROUND_TRIP}\"
echo ---STATUS---
sudo systemctl status ralph-supervisor.service --no-pager | sed -n '1,18p'
")" || die "verify SSH failed" 4
echo "$VERIFY_OUT"

IS_ACTIVE="$(echo "$VERIFY_OUT" | awk -F= '/^IS_ACTIVE=/{print $2}')"
IS_ENABLED="$(echo "$VERIFY_OUT" | awk -F= '/^IS_ENABLED=/{print $2}')"
SOCK_EXISTS="$(echo "$VERIFY_OUT" | awk -F= '/^SOCK_EXISTS=/{print $2}')"
ROUND_TRIP="$(echo "$VERIFY_OUT" | sed -n 's/^ROUND_TRIP=//p')"

[[ "$IS_ACTIVE" == "active" ]] \
  || die "VERIFY: systemctl is-active = '${IS_ACTIVE}' (expected 'active')" 4
[[ "$IS_ENABLED" == "enabled" ]] \
  || die "VERIFY: systemctl is-enabled = '${IS_ENABLED}' (expected 'enabled')" 4
[[ "$SOCK_EXISTS" == "YES" ]] \
  || die "VERIFY: socket file ${WSL_SOCKET} missing" 4
[[ "$ROUND_TRIP" == *'"ok": true'* ]] \
  || die "VERIFY: socket round-trip did not return ok=true: ${ROUND_TRIP}" 4

say "✅ ralph-supervisor.service is active+enabled, socket round-trip ok=true"
echo "INSTALL_OK"
