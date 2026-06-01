#!/usr/bin/env bash
#
# apply_knowledge_health_env.sh
# ------------------------------------------------------------------------------
# Idempotently append the 4 knowledge-store-health env keys to the live
# ~/openhands-app.env on the WSL host. (PRD POCKETHANDS_KNOWLEDGE_HEALTH_FIX §4.B,
# tracker T-KH-S6.)
#
# Keys appended (alphabetical, matching the systemd unit order in §4.C):
#   OH_MEMPALACE_DB_PATH=           (empty default — server auto-detects)
#   OH_MEMPALACE_PALACE_PATH=       (empty default — server uses its built-in default)
#   OH_OBSIDIAN_MODE=local_only     (sensible WSL default)
#   OH_OBSIDIAN_VAULT_PATH=         (empty default — only used in server_mounted mode)
#
# Auto-mine lifecycle keys (PRD POCKETHANDS_MEMPALACE_AUTOMINE_LIFECYCLE_WIRING §5.1,
# tracker AC-8). These enable the per-user MemPalace auto-mine background loop that
# wires up the previously-orphaned per-user mining trigger:
#   OH_MEMPALACE_AUTOMINE_ENABLED=1            (kill-switch; code default '0' = inert)
#   OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600    (idle-mine tick interval)
# Optional operator overrides (NOT written by this script — set by hand if needed):
#   # OH_MEMPALACE_MINE_COMMAND=...      (lock-aware in-container mine invocation)
#   # OH_MEMPALACE_STALE_AFTER_HOURS=... (override the staleness gate threshold)
#
# Behaviour:
#   * Idempotent. Safe to run repeatedly. A key that is ALREADY present
#     (even if empty) is left untouched — operator overrides are preserved.
#   * NEVER prints the env file's contents (it holds secrets). Prints only the
#     names of keys it added, or a "no-op" line.
#   * Enforces mode 0600 and (on the WSL host) verifies owner claude:claude.
#   * Exits 0 on success, 1 with a clear stderr message on any failure.
#
# Transport is injected so the logic can be unit-tested without a live host:
#   SSH_RUNNER           Command that reads a bash program on stdin and runs it
#                        where the env file lives. Default: the documented
#                        sshpass -> ssh -> wsl chain (AGENTS.md). The unit test
#                        sets SSH_RUNNER=bash to run the program locally.
#   OH_ENV_FILE          Path to the env file on the target.
#                        Default: /home/claude/openhands-app.env
#   KH_SKIP_OWNER_CHECK  Set to 1 to skip the claude:claude ownership check
#                        (used by the local unit test on macOS, where the owner
#                        is not claude and `stat -c` is unavailable). Mode 0600
#                        is still enforced.
# ------------------------------------------------------------------------------
set -euo pipefail

OH_ENV_FILE="${OH_ENV_FILE:-/home/claude/openhands-app.env}"
SSH_RUNNER="${SSH_RUNNER:-}"
KH_SKIP_OWNER_CHECK="${KH_SKIP_OWNER_CHECK:-0}"

# Emit the idempotent program that runs WHERE the env file lives. Values that
# differ per-invocation (the file path, the owner-check flag) are baked in here
# so nothing has to survive env-var propagation across the ssh/wsl boundary.
build_program() {
  cat <<PROG
set -eu
ENV_FILE="${OH_ENV_FILE}"
SKIP_OWNER="${KH_SKIP_OWNER_CHECK}"

if [ ! -f "\$ENV_FILE" ]; then
  echo "ERROR: env file not found: \$ENV_FILE" >&2
  exit 1
fi

added=""
# ensure_key KEY DEFAULT — append "KEY=DEFAULT" only if KEY is not already set.
ensure_key() {
  k="\$1"
  v="\$2"
  # Match an active assignment for the key (allow leading whitespace; a
  # commented "#KEY=" line does NOT count as present).
  if grep -qE "^[[:space:]]*\${k}=" "\$ENV_FILE"; then
    return 0
  fi
  printf '%s=%s\n' "\$k" "\$v" >> "\$ENV_FILE"
  added="\${added}\${k} "
}

ensure_key OH_MEMPALACE_DB_PATH ""
ensure_key OH_MEMPALACE_PALACE_PATH ""
ensure_key OH_OBSIDIAN_MODE "local_only"
ensure_key OH_OBSIDIAN_VAULT_PATH ""

# Per-user MemPalace auto-mine lifecycle keys (PRD §5.1). The ENABLED flag is the
# kill-switch the new _per_user_mining_lifespan reads; code defaults to '0' (inert)
# so setting it here is what actually turns idle auto-mining on in production.
ensure_key OH_MEMPALACE_AUTOMINE_ENABLED "1"
ensure_key OH_MEMPALACE_MINE_INTERVAL_SECONDS "3600"

# Enforce 0600 (idempotent) — the file holds secrets.
chmod 600 "\$ENV_FILE"

# Verify ownership on the WSL host (skipped in the local unit test).
if [ "\$SKIP_OWNER" != "1" ]; then
  owner="\$(stat -c '%U:%G' "\$ENV_FILE" 2>/dev/null || true)"
  if [ -n "\$owner" ] && [ "\$owner" != "claude:claude" ]; then
    echo "ERROR: \$ENV_FILE owner is \$owner, expected claude:claude" >&2
    exit 1
  fi
fi

# Report ONLY which keys were added — never the file contents.
if [ -z "\$added" ]; then
  echo "no-op: all knowledge-health + automine keys already present"
else
  echo "added knowledge-health / automine env keys (newly written keys below):"
  for kk in \$added; do
    echo "  + \$kk"
  done
fi
PROG
}

if [ -z "$SSH_RUNNER" ]; then
  pw_file="$HOME/.config/openhandapp/wsl_password"
  if [ ! -f "$pw_file" ]; then
    echo "ERROR: WSL password file not found: $pw_file" >&2
    echo "       (run from the Mac with the AGENTS.md ssh credentials in place,)" >&2
    echo "       (or set SSH_RUNNER to inject a transport — see header.)" >&2
    exit 1
  fi
  build_program | sshpass -p "$(cat "$pw_file")" ssh MVRAdmin@100.74.102.102 \
    "wsl -d Ubuntu-24.04 --user claude -- bash -s"
else
  build_program | $SSH_RUNNER
fi
