#!/usr/bin/env bash
#
# test_apply_knowledge_health_env.sh — T-KH-D1
# ------------------------------------------------------------------------------
# Unit test for apply_knowledge_health_env.sh (PRD §4.B, tracker T-KH-S6).
#
# Verifies, against a throwaway fixture env file (the SSH layer is mocked by
# pointing SSH_RUNNER at a local `bash`):
#   1. First run appends all 4 knowledge-health keys with the right defaults.
#   2. The script NEVER echoes the env file's contents (no secret leak).
#   3. Pre-existing keys are preserved untouched.
#   4. Second run is a no-op (no duplicate keys, reports "no-op", exits 0).
#
# Plain `set -e` shell test: any failed assertion exits non-zero.
# ------------------------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPLY="$SCRIPT_DIR/../../server/scripts/apply_knowledge_health_env.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$APPLY" ] || fail "script under test not found: $APPLY"

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/kh-env-test.XXXXXX")"
trap 'rm -rf "$tmpdir"' EXIT
FIXTURE="$tmpdir/openhands-app.env"

# Seed a fixture resembling the live env file, including a secret-looking line
# so we can assert it is never echoed to stdout.
cat > "$FIXTURE" <<'EOF'
POCKETHANDS_IMAGE=pockethands-openhands:abc1234-v20
OPENHANDS_AUTH_STRATEGY=github_oauth
OPENHANDS_JWT_SECRET=do-not-leak-this-secret
EOF
chmod 600 "$FIXTURE"

run_apply() {
  SSH_RUNNER=bash OH_ENV_FILE="$FIXTURE" KH_SKIP_OWNER_CHECK=1 bash "$APPLY"
}

# --- Run 1: should add all 4 keys ---------------------------------------------
out1="$(run_apply)" || fail "run 1 exited non-zero"

if printf '%s\n' "$out1" | grep -q "do-not-leak-this-secret"; then
  fail "run 1 leaked env file contents to stdout"
fi

# Exact default values (grep -x = whole-line match).
grep -qx "OH_MEMPALACE_DB_PATH="        "$FIXTURE" || fail "OH_MEMPALACE_DB_PATH missing/wrong (want empty)"
grep -qx "OH_MEMPALACE_PALACE_PATH="    "$FIXTURE" || fail "OH_MEMPALACE_PALACE_PATH missing/wrong (want empty)"
grep -qx "OH_OBSIDIAN_MODE=local_only"  "$FIXTURE" || fail "OH_OBSIDIAN_MODE missing/wrong (want local_only)"
grep -qx "OH_OBSIDIAN_VAULT_PATH="      "$FIXTURE" || fail "OH_OBSIDIAN_VAULT_PATH missing/wrong (want empty)"

# Per-user MemPalace auto-mine lifecycle keys (PRD §5.1, tracker T-6/AC-8).
grep -qx "OH_MEMPALACE_AUTOMINE_ENABLED=1"        "$FIXTURE" || fail "OH_MEMPALACE_AUTOMINE_ENABLED missing/wrong (want 1)"
grep -qx "OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600" "$FIXTURE" || fail "OH_MEMPALACE_MINE_INTERVAL_SECONDS missing/wrong (want 3600)"

# Pre-existing keys preserved.
grep -qx "OPENHANDS_AUTH_STRATEGY=github_oauth" "$FIXTURE" || fail "pre-existing key was lost"
grep -qx "OPENHANDS_JWT_SECRET=do-not-leak-this-secret" "$FIXTURE" || fail "pre-existing secret was lost"

# --- Run 2: should be a no-op -------------------------------------------------
out2="$(run_apply)" || fail "run 2 exited non-zero"

if ! printf '%s\n' "$out2" | grep -qi "no-op"; then
  fail "run 2 did not report a no-op (output: $out2)"
fi

# No duplicate keys after the second run.
for key in OH_MEMPALACE_DB_PATH OH_MEMPALACE_PALACE_PATH OH_OBSIDIAN_MODE OH_OBSIDIAN_VAULT_PATH \
           OH_MEMPALACE_AUTOMINE_ENABLED OH_MEMPALACE_MINE_INTERVAL_SECONDS; do
  n="$(grep -cE "^${key}=" "$FIXTURE" || true)"
  [ "$n" -eq 1 ] || fail "key $key appears $n time(s) after run 2 (expected exactly 1)"
done

echo "PASS: T-KH-D1 — apply_knowledge_health_env.sh adds 4 health + 2 automine keys w/ correct defaults, idempotent no-op on rerun, no content leak"
