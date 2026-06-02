#!/usr/bin/env bash
# Script test for Oracle Prime PRD T6a — "Loop-level spiral detection + threshold
# + config" (§4.6 / §4.6.1 counter semantics).
#
# Mechanism: source _loop_inner.sh as a library (RALPH_LOOP_INNER_LIB=1) so we can
# drive the PURE loop-level spiral functions (loop_spiral_track,
# resolve_loop_fail_limit, loop_prime_enabled) directly — no loop body, no runner,
# no network. The driver shares the SAME functions, so this exercises the real
# detection logic.
#
# Asserts:
#   1. Increment-AFTER semantics: a loop-level spiral is declared exactly at the
#      3rd consecutive same-task HANG (NOT at the 2nd).
#   2. Same for consecutive FAILS (the other hooked signal).
#   3. The counter RESETS when a DIFFERENT task becomes first-unchecked
#      (interleaving a distinct task breaks the streak).
#   4. The counter RESETS when the task line is checked off (new first-unchecked
#      text → fresh streak).
#   5. An OK outcome (genuine progress) clears the counters.
#   6. Fallback: loop_fail_limit unset → resolve_loop_fail_limit uses
#      loop.same_task_hang_limit; oracle_prime.loop_fail_limit set → uses it;
#      neither set → 3.
#   7. Both config sources (global config.json.tmpl + the per-project scaffold
#      produced by ralph_init.sh) carry loop_fail_limit: 3.
#   8. The master kill switch reads through loop_prime_enabled.
#   9. bash -n clean on _loop_inner.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
RALPH_SKILL="$(cd "$RALPH_SCRIPTS/.." && pwd)"
LOOP_INNER="$RALPH_SCRIPTS/_loop_inner.sh"
TMPL="$RALPH_SKILL/templates/config.json.tmpl"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }

# --- bash -n gate ------------------------------------------------------------
if bash -n "$LOOP_INNER"; then ok "bash -n clean on _loop_inner.sh"; else bad "bash -n failed on _loop_inner.sh"; fi

# --- source the driver as a library -----------------------------------------
# CONFIG is referenced by resolve_loop_fail_limit / loop_prime_enabled at call
# time only; set a placeholder so set -u is happy while sourcing.
CONFIG="/dev/null"
# shellcheck source=/dev/null
RALPH_LOOP_INNER_LIB=1 source "$LOOP_INNER"
# _common.sh (sourced transitively) enables `set -e`; this test deliberately
# calls functions that return non-zero (no-spiral path), so disable errexit.
set +e

type loop_spiral_track       >/dev/null 2>&1 && ok "loop_spiral_track defined"       || bad "loop_spiral_track missing"
type resolve_loop_fail_limit >/dev/null 2>&1 && ok "resolve_loop_fail_limit defined" || bad "resolve_loop_fail_limit missing"
type loop_prime_enabled      >/dev/null 2>&1 && ok "loop_prime_enabled defined"      || bad "loop_prime_enabled missing"

# Reset the shared tracker state. loop_spiral_track MUST be called DIRECTLY (never
# inside a command-substitution subshell) so the rolling globals accumulate in the
# parent; read the per-call result off LOOP_SPIRAL_DECLARED (1 = declared).
reset_state() { LOOP_SPIRAL_TASK=""; LOOP_SPIRAL_HANG_COUNT=0; LOOP_SPIRAL_FAIL_COUNT=0; LOOP_SPIRAL_DECLARED=0; }

TASK_A="- [ ] T99 — do the thing"
TASK_B="- [ ] T100 — a different thing"

# --- 1. hang: declared exactly at the 3rd, not the 2nd ----------------------
reset_state
loop_spiral_track hang "$TASK_A" 3; r1=$LOOP_SPIRAL_DECLARED
loop_spiral_track hang "$TASK_A" 3; r2=$LOOP_SPIRAL_DECLARED
loop_spiral_track hang "$TASK_A" 3; r3=$LOOP_SPIRAL_DECLARED
[[ "$r1" == 0 ]] && ok "hang #1 → no spiral"           || bad "hang #1 wrongly declared ('$r1')"
[[ "$r2" == 0 ]] && ok "hang #2 → no spiral (not 2nd)" || bad "hang #2 wrongly declared ('$r2')"
[[ "$r3" == 1 ]] && ok "hang #3 → SPIRAL (increment-AFTER, fires at 3rd)" || bad "hang #3 did NOT declare ('$r3')"

# --- 2. fail path: same semantics -------------------------------------------
reset_state
loop_spiral_track fail "$TASK_A" 3; f1=$LOOP_SPIRAL_DECLARED
loop_spiral_track fail "$TASK_A" 3; f2=$LOOP_SPIRAL_DECLARED
loop_spiral_track fail "$TASK_A" 3; f3=$LOOP_SPIRAL_DECLARED
[[ "$f1" == 0 && "$f2" == 0 ]] && ok "fail #1,#2 → no spiral" || bad "fail #1/#2 wrongly declared ('$f1'/'$f2')"
[[ "$f3" == 1 ]] && ok "fail #3 → SPIRAL"                     || bad "fail #3 did NOT declare ('$f3')"

# --- 3. reset when a DIFFERENT task interleaves -----------------------------
reset_state
loop_spiral_track hang "$TASK_A" 3   # A:1
loop_spiral_track hang "$TASK_A" 3   # A:2
loop_spiral_track hang "$TASK_B" 3   # B:1 (resets, rebinds to B)
loop_spiral_track hang "$TASK_A" 3; i3=$LOOP_SPIRAL_DECLARED   # back to A → A:1 (reset, NOT 3)
[[ "$i3" == 0 ]] && ok "distinct task interleaved → streak reset (no spiral)" || bad "interleaved distinct task did NOT reset ('$i3')"
[[ "$LOOP_SPIRAL_HANG_COUNT" -eq 1 ]] && ok "hang count is 1 after reset+rebind to A" || bad "hang count after reset = $LOOP_SPIRAL_HANG_COUNT (want 1)"

# --- 4. reset when the task is checked off (new first-unchecked text) --------
reset_state
loop_spiral_track fail "$TASK_A" 3   # A:1
loop_spiral_track fail "$TASK_A" 3   # A:2
# A gets checked off → next first-unchecked is TASK_B
loop_spiral_track fail "$TASK_B" 3; c1=$LOOP_SPIRAL_DECLARED   # B:1
[[ "$c1" == 0 ]] && ok "task checked off → counter resets for new task" || bad "checked-off reset failed ('$c1')"
[[ "$LOOP_SPIRAL_FAIL_COUNT" -eq 1 && "$LOOP_SPIRAL_TASK" == "$TASK_B" ]] \
  && ok "rebound to new first-unchecked with fresh count" \
  || bad "rebind failed (count=$LOOP_SPIRAL_FAIL_COUNT task='$LOOP_SPIRAL_TASK')"

# --- 5. OK outcome clears counters ------------------------------------------
reset_state
loop_spiral_track hang "$TASK_A" 3   # A:1
loop_spiral_track hang "$TASK_A" 3   # A:2
loop_spiral_track ok   "$TASK_A" 3   # clears
loop_spiral_track hang "$TASK_A" 3; o1=$LOOP_SPIRAL_DECLARED   # A:1 again
[[ "$o1" == 0 && "$LOOP_SPIRAL_HANG_COUNT" -eq 1 ]] && ok "OK outcome clears counters" \
  || bad "OK did not clear (count=$LOOP_SPIRAL_HANG_COUNT decl='$o1')"

# --- 6. limit resolution + fallback -----------------------------------------
mk_cfg() { local f; f="$(mktemp -t ralph-OpenHandApp-iter007-cfg.XXXXXX)"; printf '%s' "$1" >"$f"; echo "$f"; }

CONFIG="$(mk_cfg '{"oracle_prime":{"loop_fail_limit":5},"loop":{"same_task_hang_limit":2}}')"
[[ "$(resolve_loop_fail_limit)" == "5" ]] && ok "loop_fail_limit set → used (5)" || bad "loop_fail_limit set not honored: $(resolve_loop_fail_limit)"

CONFIG="$(mk_cfg '{"oracle_prime":{},"loop":{"same_task_hang_limit":2}}')"
[[ "$(resolve_loop_fail_limit)" == "2" ]] && ok "loop_fail_limit unset → falls back to same_task_hang_limit (2)" \
  || bad "fallback to same_task_hang_limit failed: $(resolve_loop_fail_limit)"

CONFIG="$(mk_cfg '{"oracle_prime":{},"loop":{}}')"
[[ "$(resolve_loop_fail_limit)" == "3" ]] && ok "neither set → default 3" || bad "default not 3: $(resolve_loop_fail_limit)"

# Fallback streak actually drives the tracker (limit=2 → spiral at 2nd hang).
CONFIG="$(mk_cfg '{"oracle_prime":{},"loop":{"same_task_hang_limit":2}}')"
reset_state
lim="$(resolve_loop_fail_limit)"
loop_spiral_track hang "$TASK_A" "$lim"; fb1=$LOOP_SPIRAL_DECLARED
loop_spiral_track hang "$TASK_A" "$lim"; fb2=$LOOP_SPIRAL_DECLARED
[[ "$fb1" == 0 && "$fb2" == 1 ]] && ok "fallback limit=2 → spiral at 2nd hang (not 1st)" \
  || bad "fallback-limit tracking wrong (1='$fb1' 2='$fb2')"

# --- 7. master kill switch read ---------------------------------------------
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true}}')"
loop_prime_enabled  && ok "loop_prime_enabled true when enabled:true"  || bad "loop_prime_enabled false for enabled:true"
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":false}}')"
loop_prime_enabled  && bad "loop_prime_enabled true for enabled:false" || ok "loop_prime_enabled false when enabled:false"
CONFIG="$(mk_cfg '{"oracle_prime":{}}')"
loop_prime_enabled  && bad "loop_prime_enabled true when key absent"   || ok "loop_prime_enabled false when enabled absent"

# --- 8. both config sources carry loop_fail_limit: 3 ------------------------
# Source A: the global template.
[[ -f "$TMPL" ]] && [[ "$(jq -r '.oracle_prime.loop_fail_limit' "$TMPL")" == "3" ]] \
  && ok "global config.json.tmpl carries oracle_prime.loop_fail_limit: 3" \
  || bad "tmpl missing loop_fail_limit:3 (got $(jq -r '.oracle_prime.loop_fail_limit' "$TMPL" 2>/dev/null))"

# Source B: the per-project scaffold. ralph_init.sh generates .ralph/config.json
# FROM the tmpl (scripts/ralph_init.sh line ~299), so the per-project config
# inherits loop_fail_limit:3 verbatim — emulate that copy and assert.
PROJ_CFG="$(mktemp -t ralph-OpenHandApp-iter007-projcfg.XXXXXX)"
cp "$TMPL" "$PROJ_CFG"
[[ "$(jq -r '.oracle_prime.loop_fail_limit' "$PROJ_CFG")" == "3" ]] \
  && ok "per-project scaffold (from tmpl via ralph_init.sh) carries loop_fail_limit: 3" \
  || bad "per-project scaffold missing loop_fail_limit:3"
grep -q 'config.json.tmpl' "$RALPH_SCRIPTS/ralph_init.sh" \
  && ok "ralph_init.sh generates .ralph/config.json from config.json.tmpl" \
  || bad "ralph_init.sh does not source config.json.tmpl"

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
