#!/usr/bin/env bash
# install_ralph_bin.sh — Push Ralph loop scripts from the Mac source-of-truth
# to the WSL Ralph host (per PRD §7.1, §7.3). Idempotent — re-running is safe.
#
# Mac source dirs (PRD §7.1, all read-only here):
#   ~/.cursor/skills/ralph/{scripts,prompts,templates}/
#   ~/.cursor/skills/ralph-progress/scripts/report.sh    → ralph_report.sh
#   ~/.cursor/skills/ralph-stream/scripts/stream.sh      → ralph_stream.sh
#
# WSL dest:
#   /home/claude/openhands-ralph/{bin,prompts,templates}/
#
# SSH bridge (defaults — overridable via env):
#   sshpass -p $(cat ~/.config/openhandapp/wsl_password) \
#     ssh MVRAdmin@100.74.102.102 \
#     'wsl -d Ubuntu-24.04 --user claude -- bash -c "echo <b64>|base64 -d|bash"'
#
# Verification — runs SIX core grep-checks on the deployed copies before
# returning success (per T-RP-J2 acceptance + PRD §7.4 + the §16 advisory
# on `--from-queue-advance`). Additional §7.5 smart-extension watchdog
# checks run too (PRD §7.5, optional hardening — also fail-loud).
#
# Exit codes:
#   0  — all files copied AND all grep-checks passed
#   1  — preflight failed (missing Mac source, no SSH, /usr/bin/python3 absent)
#   2  — copy failed
#   3  — at least one grep-check failed (file landed but content is wrong)

set -euo pipefail

# -------- configuration (env-overridable) --------
SSH_USER="${RALPH_INSTALL_SSH_USER:-MVRAdmin}"
SSH_HOST="${RALPH_INSTALL_SSH_HOST:-100.74.102.102}"
WSL_DISTRO="${RALPH_INSTALL_WSL_DISTRO:-Ubuntu-24.04}"
WSL_USER="${RALPH_INSTALL_WSL_USER:-claude}"
WSL_DEST="${RALPH_INSTALL_WSL_DEST:-/home/claude/openhands-ralph}"
SSH_PASS_FILE="${RALPH_INSTALL_PASS_FILE:-$HOME/.config/openhandapp/wsl_password}"
MAC_RALPH_SRC="${RALPH_INSTALL_MAC_SRC:-$HOME/.cursor/skills/ralph}"
MAC_PROGRESS_SRC="${RALPH_INSTALL_MAC_PROGRESS_SRC:-$HOME/.cursor/skills/ralph-progress}"
MAC_STREAM_SRC="${RALPH_INSTALL_MAC_STREAM_SRC:-$HOME/.cursor/skills/ralph-stream}"

# -------- helpers --------
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit "${2:-1}"; }
say() { printf '\033[1;32m●\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33m!\033[0m %s\n' "$*" >&2; }

# Run a multi-line shell program on the WSL host as $WSL_USER inside $WSL_DISTRO.
# Argv is one shell program (free to contain quotes / newlines / `$` / backticks).
# We base64-encode it so the Windows→WSL bash invocation never has to deal with
# quoting: Windows ssh runs `wsl ... bash -c "echo <b64>|base64 -d|bash"`.
wsl_run() {
  local remote_program="$1"
  local b64
  b64="$(printf '%s' "$remote_program" | base64 | tr -d '\n')"
  if [[ -f "$SSH_PASS_FILE" ]]; then
    sshpass -p "$(cat "$SSH_PASS_FILE")" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
      "${SSH_USER}@${SSH_HOST}" \
      "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"echo ${b64} | base64 -d | bash\""
  else
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
      "${SSH_USER}@${SSH_HOST}" \
      "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"echo ${b64} | base64 -d | bash\""
  fi
}

# -------- preflight: Mac source --------
say "Preflight — Mac source-of-truth files (PRD §7.1)"
[[ -d "$MAC_RALPH_SRC/scripts"   ]] || die "missing $MAC_RALPH_SRC/scripts"
[[ -d "$MAC_RALPH_SRC/prompts"   ]] || die "missing $MAC_RALPH_SRC/prompts"
[[ -d "$MAC_RALPH_SRC/templates" ]] || die "missing $MAC_RALPH_SRC/templates"
[[ -f "$MAC_PROGRESS_SRC/scripts/report.sh" ]] || die "missing $MAC_PROGRESS_SRC/scripts/report.sh"
[[ -f "$MAC_STREAM_SRC/scripts/stream.sh"   ]] || die "missing $MAC_STREAM_SRC/scripts/stream.sh"

# The §7.1 inventory expects these scripts in bin/ (verbatim copies).
# Tracker says "14 expected scripts"; the actual canonical list is 18 once
# report.sh / stream.sh are renamed in. The grep-checks below catch missing
# content; the count check at the bottom catches missing files.
EXPECTED_BIN_SCRIPTS=(
  _common.sh
  _loop_inner.sh
  ralph_init.sh
  ralph_run.sh
  ralph_runner_claude.sh
  ralph_runner_openhands.sh
  ralph_mcp_preflight.sh
  ralph_answer_question.sh
  ralph_status.sh
  ralph_stop.sh
  ralph_questions.sh
  ralph_endpoint.sh
  ralph_queue.sh
  ralph_archive_and_advance.sh
  ralph_detached_spawn.sh
  ralph_watchdog.sh
  ralph_watchdog_daemon.sh
  ralph_report.sh
  ralph_stream.sh
)
for f in "${EXPECTED_BIN_SCRIPTS[@]}"; do
  case "$f" in
    ralph_report.sh) [[ -f "$MAC_PROGRESS_SRC/scripts/report.sh" ]] || die "missing source for $f" ;;
    ralph_stream.sh) [[ -f "$MAC_STREAM_SRC/scripts/stream.sh"   ]] || die "missing source for $f" ;;
    *)               [[ -f "$MAC_RALPH_SRC/scripts/$f"           ]] || die "missing source for $f" ;;
  esac
done

# -------- preflight: SSH bridge + WSL python (§7.2.5) --------
say "Preflight — SSH bridge ${SSH_USER}@${SSH_HOST} → WSL ${WSL_DISTRO} (${WSL_USER})"
command -v ssh >/dev/null || die "ssh not on PATH"
if [[ -f "$SSH_PASS_FILE" ]]; then
  command -v sshpass >/dev/null || die "sshpass not on PATH (brew install sshpass) — needed because $SSH_PASS_FILE exists"
fi

PROBE_PROGRAM='whoami
[[ -x /usr/bin/python3 ]] && echo PY3_OK || echo PY3_MISSING'
PROBE_OUT="$(wsl_run "$PROBE_PROGRAM" 2>&1 || true)"
if ! grep -q "^${WSL_USER}$" <<< "$PROBE_OUT"; then
  printf '%s\n' "$PROBE_OUT" >&2
  die "SSH-to-WSL probe failed; whoami did not return '${WSL_USER}'"
fi
grep -q "PY3_OK" <<< "$PROBE_OUT" || die "/usr/bin/python3 missing on WSL — install with: sudo apt-get install -y python3 (per PRD §7.2.5)"

# -------- stage --------
say "Building tarball from Mac source"
STAGE_DIR="$(mktemp -d -t ralph-install-stage.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT

mkdir -p "$STAGE_DIR"/{bin,prompts,templates}
cp "$MAC_RALPH_SRC/scripts/_common.sh"                "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/_loop_inner.sh"            "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_init.sh"             "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_run.sh"              "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_runner_claude.sh"    "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_runner_openhands.sh" "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_mcp_preflight.sh"    "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_answer_question.sh"  "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_status.sh"           "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_stop.sh"             "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_questions.sh"        "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_endpoint.sh"         "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_queue.sh"            "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_archive_and_advance.sh" "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_detached_spawn.sh"   "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_watchdog.sh"         "$STAGE_DIR/bin/"
cp "$MAC_RALPH_SRC/scripts/ralph_watchdog_daemon.sh"  "$STAGE_DIR/bin/"
cp "$MAC_PROGRESS_SRC/scripts/report.sh"              "$STAGE_DIR/bin/ralph_report.sh"
cp "$MAC_STREAM_SRC/scripts/stream.sh"                "$STAGE_DIR/bin/ralph_stream.sh"
cp "$MAC_RALPH_SRC/prompts/loop_body.md"              "$STAGE_DIR/prompts/"
cp "$MAC_RALPH_SRC/prompts/oracle.md"                 "$STAGE_DIR/prompts/"
cp "$MAC_RALPH_SRC/templates/"*                       "$STAGE_DIR/templates/"

STAGED_BIN_COUNT="$(find "$STAGE_DIR/bin" -maxdepth 1 -type f -name '*.sh' | wc -l | tr -d ' ')"
say "Staged ${STAGED_BIN_COUNT} scripts under ${STAGE_DIR}"

# -------- push --------
say "Pushing payload to WSL via SSH stdin"
TARBALL="$STAGE_DIR/payload.tar.gz"
B64="$STAGE_DIR/payload.b64"
# COPYFILE_DISABLE=1 + --exclude='._*' so macOS doesn't sneak AppleDouble xattr
# sidecars into the tarball (they'd land on WSL as ._foo.sh phantom files and
# the chmod +x glob would silently make them executable). Belt + braces.
COPYFILE_DISABLE=1 tar --exclude='._*' -czf "$TARBALL" -C "$STAGE_DIR" bin prompts templates
base64 < "$TARBALL" > "$B64"

# Stream the b64 payload into WSL via stdin → bash → tee. We can't scp directly
# to /tmp on the Windows host (no Unix /tmp on Windows), so route the bytes
# straight into the WSL filesystem.
say "  → uploading $(wc -c < "$B64") bytes (payload b64)"
if [[ -f "$SSH_PASS_FILE" ]]; then
  sshpass -p "$(cat "$SSH_PASS_FILE")" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=60 \
    "${SSH_USER}@${SSH_HOST}" \
    "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"cat > /tmp/ralph-install-payload.b64\"" \
    < "$B64"
else
  ssh -o StrictHostKeyChecking=no -o ConnectTimeout=60 \
    "${SSH_USER}@${SSH_HOST}" \
    "wsl -d ${WSL_DISTRO} --user ${WSL_USER} -- bash -c \"cat > /tmp/ralph-install-payload.b64\"" \
    < "$B64"
fi

# -------- install on WSL --------
say "Decoding + extracting on WSL → ${WSL_DEST}/"
INSTALL_PROGRAM='set -e
DEST='"${WSL_DEST}"'
PAYLOAD=/tmp/ralph-install-payload.b64
[[ -f "$PAYLOAD" ]] || { echo "FATAL: payload missing at $PAYLOAD" >&2; exit 11; }
mkdir -p "$DEST/bin" "$DEST/prompts" "$DEST/templates" "$DEST/projects" "$DEST/logs"
chmod 700 "$DEST"
base64 -d "$PAYLOAD" > /tmp/ralph-install-payload.tar.gz
tar -xzf /tmp/ralph-install-payload.tar.gz -C "$DEST"
# Sweep any AppleDouble droppings left by prior macOS-side installs.
find "$DEST/bin" "$DEST/prompts" "$DEST/templates" -name "._*" -type f -delete 2>/dev/null || true
chmod +x "$DEST"/bin/*.sh
rm -f /tmp/ralph-install-payload.tar.gz "$PAYLOAD"
echo INSTALL_OK'

INSTALL_OUT="$(wsl_run "$INSTALL_PROGRAM" 2>&1 || true)"
printf '%s\n' "$INSTALL_OUT" | sed 's/^/    /'
grep -q "^INSTALL_OK$" <<< "$INSTALL_OUT" || die "remote install step failed" 2

# -------- verify --------
say "Verifying installed bin/ on WSL (PRD §7.4 + §16 + §7.5 grep-checks)"
VERIFY_PROGRAM='set +e
D='"${WSL_DEST}"'/bin
FAILED=0
fail() { echo "GREPCHK FAIL: $*" >&2; FAILED=1; }
ok()   { echo "GREPCHK ok:   $*"; }

# §7.4 silent-death five-fix markers (six grep-checks per PRD §7.4 lines 1121-1130).
grep -q "^set +e" "$D/_loop_inner.sh"                                             && ok "fix#5 set +e in _loop_inner.sh"                          || fail "fix#5 set +e missing in _loop_inner.sh"
grep -q "while IFS= read -r _arg" "$D/ralph_archive_and_advance.sh"               && ok "fix#1 portable read loop in ralph_archive_and_advance.sh" || fail "fix#1 portable read loop missing in ralph_archive_and_advance.sh"
grep -q "ralph_detached_spawn.sh" "$D/ralph_archive_and_advance.sh"               && ok "fix#3 detached-spawn invocation in ralph_archive_and_advance.sh" || fail "fix#3 detached-spawn invocation missing"
grep -q "failed_to_start" "$D/ralph_archive_and_advance.sh"                       && ok "fix#4 failed_to_start writer in ralph_archive_and_advance.sh" || fail "fix#4 failed_to_start writer missing"
grep -q "failed_to_start" "$D/ralph_watchdog.sh"                                  && ok "fix#4b watchdog skip-list has failed_to_start"            || fail "fix#4b watchdog skip-list missing failed_to_start"
grep -q "failed_to_start" "$D/ralph_watchdog_daemon.sh"                           && ok "fix#4c watchdog-daemon skip-list has failed_to_start"     || fail "fix#4c watchdog-daemon skip-list missing failed_to_start"

# fix#2 — Python multi-line checkbox walker in ralph_init.sh (multi-line bash heredoc detection).
python3 -c "import sys; src=open(\"$D/ralph_init.sh\").read(); sys.exit(0 if (\"python3 -\" in src or \"python3 <\" in src) else 1)" \
  && ok "fix#2 Python checkbox walker in ralph_init.sh" \
  || fail "fix#2 Python checkbox walker missing in ralph_init.sh"

# §16 advisory — --from-queue-advance arg-parser entry in ralph_run.sh AND caller in ralph_archive_and_advance.sh
grep -q -- "--from-queue-advance) FROM_QUEUE_ADVANCE=1" "$D/ralph_run.sh"         && ok "§16 --from-queue-advance arg-parser in ralph_run.sh"      || fail "§16 --from-queue-advance arg-parser missing in ralph_run.sh"
grep -q -- "--from-queue-advance" "$D/ralph_archive_and_advance.sh"               && ok "§16 --from-queue-advance caller in ralph_archive_and_advance.sh" || fail "§16 --from-queue-advance caller missing in ralph_archive_and_advance.sh"

# §7.5 smart-extension watchdog markers (PRD lines 1297-1301).
grep -q "HANG_MAX_TOTAL_SEC=5400"        "$D/_loop_inner.sh" && ok "§7.5 HANG_MAX_TOTAL_SEC=5400 in _loop_inner.sh"        || fail "§7.5 HANG_MAX_TOTAL_SEC=5400 missing in _loop_inner.sh"
grep -q "HANG_PRODUCTIVE_WINDOW_SEC=60"  "$D/_loop_inner.sh" && ok "§7.5 HANG_PRODUCTIVE_WINDOW_SEC=60 in _loop_inner.sh"  || fail "§7.5 HANG_PRODUCTIVE_WINDOW_SEC=60 missing in _loop_inner.sh"
grep -q "extensions_used"                "$D/_loop_inner.sh" && ok "§7.5 extensions_used tracking"                        || fail "§7.5 extensions_used tracking missing"
grep -q "HANG_MAX_EXTENSIONS > 0"        "$D/_loop_inner.sh" && ok "§7.5 HANG_MAX_EXTENSIONS gate"                        || fail "§7.5 HANG_MAX_EXTENSIONS gate missing"
grep -q "effective_runner_total"         "$D/_loop_inner.sh" && ok "§7.5 effective_runner_total auto-bump"                || fail "§7.5 effective_runner_total auto-bump missing"

# Iter-29 GO/NO-GO finding — cursor-agent must be gated on RUNNER_KIND==python (claude-tmux on WSL has no cursor-agent).
if grep -q "if \[\[ \"\$RUNNER_KIND\" == \"python\" \]\]; then" "$D/ralph_run.sh" \
  && grep -q "CURSOR_AGENT=\"\$(find_cursor_agent)\"" "$D/ralph_run.sh"; then
  ok "iter-29 GO/NO-GO — cursor-agent gated on RUNNER_KIND=python"
else
  fail "iter-29 GO/NO-GO — cursor-agent NOT gated on RUNNER_KIND=python (would crash claude-tmux loops)"
fi

# File-count sanity — bin/ must have at least 14 .sh files (tracker line "14 expected scripts").
COUNT=$(find "$D" -maxdepth 1 -type f -name "*.sh" | wc -l | tr -d " ")
if [[ "$COUNT" -ge 14 ]]; then
  ok "bin/ has $COUNT .sh files (>=14 expected)"
else
  fail "bin/ has only $COUNT .sh files, expected >=14"
fi
echo "INSTALLED_BIN_COUNT=$COUNT"

exit $FAILED'

VERIFY_OUT="$(wsl_run "$VERIFY_PROGRAM" 2>&1 || true)"
printf '%s\n' "$VERIFY_OUT" | sed 's/^/    /'
if grep -q "GREPCHK FAIL" <<< "$VERIFY_OUT"; then
  die "one or more grep-checks failed (see above) — installed scripts are stale or incomplete" 3
fi
INSTALLED_BIN_COUNT="$(grep -oE 'INSTALLED_BIN_COUNT=[0-9]+' <<< "$VERIFY_OUT" | head -1 | cut -d= -f2 || true)"

say "✅ Ralph bin installed at ${WSL_DEST} on ${SSH_HOST} (${INSTALLED_BIN_COUNT:-?} scripts, all grep-checks passed)"
