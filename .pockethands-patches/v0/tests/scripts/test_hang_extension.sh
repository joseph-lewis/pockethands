#!/usr/bin/env bash
#
# test_hang_extension.sh — T13 smart hang-extension (watchdog log-growth) tests
# ------------------------------------------------------------------------------
# Verifies the growth-check decision wired into run_one_iter()'s hang watchdog in
#   .cursor/skills/ralph/scripts/_loop_inner.sh
#
# Acceptance (tracker T13):
#   - the extension fires for a GROWING log (slow-but-alive)
#   - the extension does NOT fire for a SILENT log (true stall → kill)
#   - bash -n is clean on _loop_inner.sh
#
# It exercises the REAL decision code (watchdog_timeout_decision) via the
# RALPH_TEST_WATCHDOG_DECISION test seam (prints "extend"/"kill" then exits
# before the loop body runs) — no runner is spawned. It also greps the watchdog
# loop to confirm the growth-check + extension wiring is present, and runs
# `bash -n` on the script under test.
#
# Plain `set -e`-style shell test mirroring test_shell_timeout.sh: any failed
# assertion increments FAIL; the script exits non-zero if FAIL > 0.
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tests/scripts/ -> repo root is four levels up.
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
LOOP_INNER="$REPO_ROOT/.cursor/skills/ralph/scripts/_loop_inner.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

[ -f "$LOOP_INNER" ] || { echo "FAIL: _loop_inner.sh under test not found: $LOOP_INNER" >&2; exit 1; }

# ---- helper: run the watchdog decision seam ----------------------------------
# Args: idle stall exts max -> echoes "extend" or "kill".
run_decision() {
  RALPH_TEST_WATCHDOG_DECISION=1 \
    WD_IDLE="$1" WD_STALL="$2" WD_EXTS="$3" WD_MAX="$4" \
    PROJECT_ROOT="/tmp" CONFIG="/dev/null" \
    bash "$LOOP_INNER" 2>/dev/null
}

# ============================================================================
echo "=== TEST 1: growing log (idle < stall, under cap) -> extend ==="
OUT="$(run_decision 10 300 0 2)"
[ "$OUT" = "extend" ] && ok "growing log extends (got '$OUT')" || bad "growing log did not extend (got '$OUT')"

echo "=== TEST 2: silent log (idle >= stall) -> kill ==="
OUT="$(run_decision 400 300 0 2)"
[ "$OUT" = "kill" ] && ok "silent log kills (got '$OUT')" || bad "silent log did not kill (got '$OUT')"

echo "=== TEST 3: idle exactly == stall -> kill (boundary, not < stall) ==="
OUT="$(run_decision 300 300 0 2)"
[ "$OUT" = "kill" ] && ok "idle==stall kills (got '$OUT')" || bad "idle==stall did not kill (got '$OUT')"

echo "=== TEST 4: cap reached (exts == max) even while growing -> kill ==="
OUT="$(run_decision 10 300 2 2)"
[ "$OUT" = "kill" ] && ok "cap reached kills despite growth (got '$OUT')" || bad "cap not enforced (got '$OUT')"

echo "=== TEST 5: under cap on second extension (exts=1) while growing -> extend ==="
OUT="$(run_decision 10 300 1 2)"
[ "$OUT" = "extend" ] && ok "1/2 extension still extends (got '$OUT')" || bad "second extension blocked (got '$OUT')"

echo "=== TEST 6: watchdog loop contains the growth-check + extension wiring ==="
if grep -q 'watchdog_timeout_decision "\$idle"' "$LOOP_INNER" \
   && grep -q 'effective_timeout=\$((effective_timeout + HANG_TIMEOUT_SEC / 2))' "$LOOP_INNER" \
   && grep -q 'ITER_EXTENSIONS=\$((ITER_EXTENSIONS + 1))' "$LOOP_INNER"; then
  ok "watchdog loop wires growth-check, half-timeout extension, and the ITER_EXTENSIONS guard"
else
  bad "watchdog loop missing growth-check / extension wiring"
fi

echo "=== TEST 7: existing hang-on-silence (stall) kill path preserved ==="
if grep -q 'stall > HANG_STALL_SEC' "$LOOP_INNER"; then
  ok "original log-stall kill path still present (unchanged behaviour)"
else
  bad "log-stall kill path missing — existing behaviour not preserved"
fi

echo "=== TEST 8: bash -n clean on _loop_inner.sh ==="
if bash -n "$LOOP_INNER" 2>/dev/null; then
  ok "bash -n clean"
else
  bad "bash -n reported syntax errors"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
