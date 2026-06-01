#!/usr/bin/env bash
#
# test_ralph_oracle_profile_resolution.sh — T3 oracle-profile resolution tests
# ------------------------------------------------------------------------------
# Verifies the config scaffolding in ralph_init.sh persists
#   runner.openhands.oracle_profile_name      (resolved per PRD §4.2:
#                                               oracle setting → worker setting → active)
#   runner.openhands.oracle_conversation_id   (initially null)
# for openhands-conversation loops.
#
# Acceptance (tracker T3):
#   - with an oracle profile set: oracle_profile_name != profile_name
#   - with no oracle profile set: oracle_profile_name == profile_name
#
# Runs the REAL ralph_init.sh end-to-end inside throwaway git repos (no network,
# no MCPs). Plain `set -e` shell test mirroring test_ralph_escalation_routing.sh:
# any failed assertion increments FAIL; the script exits non-zero if FAIL > 0.
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tests/scripts/ -> repo root is four levels up:
#   .pockethands-patches/v0/tests/scripts/  ->  repo root
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
INIT="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_init.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

command -v jq      >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
command -v git     >/dev/null 2>&1 || { echo "SKIP: git not installed"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }
[ -f "$INIT" ] || { echo "FAIL: ralph_init.sh under test not found: $INIT" >&2; exit 1; }

# ---- fixture builder ---------------------------------------------------------
# Scaffolds a throwaway project with a 1-checkbox PRD and runs ralph_init.sh as
# the openhands-conversation runner with the given worker/oracle overrides.
# Echoes the resulting .ralph/config.json path. Extra args are forwarded verbatim.
run_init() {
  local worker="$1"; shift
  local dir; dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-oracle-init.XXXXXX")"
  (
    cd "$dir"
    git init -q
    git config user.email ralph@local
    git config user.name  ralph
    printf '# PRD\n\n- [ ] T1 — do a thing.\n' > prd.md
    git add -A
    git commit -q -m "seed" >/dev/null 2>&1
  )
  local args=( "$dir/prd.md" --project-root "$dir" --stack generic
               --runner-kind openhands-conversation )
  [ -n "$worker" ] && args+=( --model-override "$worker" )
  args+=( "$@" )
  bash "$INIT" "${args[@]}" >"$dir/init.log" 2>&1 || {
    echo "FAIL: ralph_init.sh exited non-zero" >&2; cat "$dir/init.log" >&2; echo ""; return 1
  }
  echo "$dir/.ralph/config.json"
}

oh_get() { jq -r "$2" "$1" 2>/dev/null; }

# ============================================================================
echo "=== TEST 1: oracle profile SET -> oracle_profile_name != profile_name ==="
CFG="$(run_init "worker-cheap" --oracle-model-override "oracle-opus")"
if [ -n "$CFG" ] && [ -f "$CFG" ]; then
  WP="$(oh_get "$CFG" '.runner.openhands.profile_name')"
  OP="$(oh_get "$CFG" '.runner.openhands.oracle_profile_name')"
  [ "$WP" = "worker-cheap" ] \
    && ok "worker profile_name stamped ('worker-cheap')" || bad "worker profile_name wrong (got '$WP')"
  [ "$OP" = "oracle-opus" ] \
    && ok "oracle_profile_name stamped ('oracle-opus')" || bad "oracle_profile_name wrong (got '$OP')"
  [ "$OP" != "$WP" ] \
    && ok "oracle_profile_name != profile_name when oracle set" || bad "oracle == worker (should differ)"
else
  bad "TEST 1: config not produced"
fi

echo "=== TEST 2: no oracle profile -> oracle_profile_name == profile_name (worker) ==="
CFG="$(run_init "worker-cheap")"
if [ -n "$CFG" ] && [ -f "$CFG" ]; then
  WP="$(oh_get "$CFG" '.runner.openhands.profile_name')"
  OP="$(oh_get "$CFG" '.runner.openhands.oracle_profile_name')"
  [ "$WP" = "worker-cheap" ] \
    && ok "worker profile_name stamped ('worker-cheap')" || bad "worker profile_name wrong (got '$WP')"
  [ "$OP" = "$WP" ] \
    && ok "oracle_profile_name == profile_name when oracle unset (got '$OP')" || bad "oracle '$OP' != worker '$WP'"
else
  bad "TEST 2: config not produced"
fi

echo "=== TEST 3: neither set -> both empty (server falls back to active), equal ==="
CFG="$(run_init "")"
if [ -n "$CFG" ] && [ -f "$CFG" ]; then
  WP="$(oh_get "$CFG" '.runner.openhands.profile_name')"
  OP="$(oh_get "$CFG" '.runner.openhands.oracle_profile_name')"
  [ "$WP" = "" ] \
    && ok "worker profile_name empty (active fallback)" || bad "worker profile_name not empty (got '$WP')"
  [ "$OP" = "$WP" ] \
    && ok "oracle_profile_name == profile_name (both empty)" || bad "oracle '$OP' != worker '$WP'"
else
  bad "TEST 3: config not produced"
fi

echo "=== TEST 4: oracle_conversation_id initialised to null ==="
CFG="$(run_init "worker-cheap" --oracle-model-override "oracle-opus")"
if [ -n "$CFG" ] && [ -f "$CFG" ]; then
  jq -e '.runner.openhands | has("oracle_conversation_id") and .oracle_conversation_id == null' "$CFG" >/dev/null \
    && ok "oracle_conversation_id present and null" || bad "oracle_conversation_id not null/missing"
else
  bad "TEST 4: config not produced"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
