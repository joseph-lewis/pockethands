#!/usr/bin/env bash
# Script test for Oracle Prime PRD T6b2 — "CRITICAL ordering: auto-skip / hard-pause
# must NOT pre-empt Prime" (§4.6.1).
#
# Mechanism: source _loop_inner.sh as a library (RALPH_LOOP_INNER_LIB=1) so we can
# drive the PURE ordering decision directly — no loop body, no runner, no network.
# The driver shares the SAME functions (it calls loop_level_action +
# clamp_max_consecutive_failures + auto_skip_allowed), so this exercises the real
# ordering logic. A handful of structural greps confirm the driver wiring (Prime
# gate FIRST, the auto_skip_allowed guard, and the startup clamp).
#
# Asserts (mapped to the T6b2 "Done when"):
#   - with same_task_hang_limit=2, loop_fail_limit=3, MAX_CONSECUTIVE_FAILURES=5,
#     Prime enabled → the EXACT order on the hang path is:
#       hang #1 → none, hang #2 → none (NOT auto_skip — the key §4.6.1 (a) guard),
#       hang #3 → prime_rescue, (Prime fails) hang #4 → auto_skip.
#   - the FAIL path: the Prime gate fires at the 3rd same-task fail BEFORE
#     oracle-escalate/hard-pause (loop_level_action returns prime_rescue, not none).
#   - the clamp: a misconfigured MAX_CONSECUTIVE_FAILURES <= loop_fail_limit (Prime
#     enabled) is clamped to loop_fail_limit+1; a healthy 5 vs 3 is left unchanged;
#     and the clamp is a NO-OP when Prime is disabled.
#   - with Prime DISABLED, the original auto-skip-at-same_task_hang_limit behaviour
#     is byte-for-byte preserved (auto_skip fires at hang_limit, no Prime gate).
#   - bash -n clean on _loop_inner.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
LOOP_INNER="$RALPH_SCRIPTS/_loop_inner.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }
command -v perl >/dev/null || { echo "perl required (driver auto-skip uses it)"; exit 2; }

# --- bash -n gate ------------------------------------------------------------
if bash -n "$LOOP_INNER"; then ok "bash -n clean on _loop_inner.sh"; else bad "bash -n failed on _loop_inner.sh"; fi

# --- source the driver as a library -----------------------------------------
CONFIG="/dev/null"   # set per-assertion below; referenced only at call time
# shellcheck source=/dev/null
RALPH_LOOP_INNER_LIB=1 source "$LOOP_INNER"
# _common.sh enables `set -e`; this test calls functions that return non-zero
# (no-action / not-allowed paths), so disable errexit.
set +e

for fn in resolve_same_task_hang_limit prime_can_intervene auto_skip_allowed \
          clamp_max_consecutive_failures loop_level_action; do
  type "$fn" >/dev/null 2>&1 && ok "$fn defined" || bad "$fn missing"
done

mk_cfg() { local f; f="$(mktemp -t ralph-OpenHandApp-iter009-cfg.XXXXXX)"; printf '%s' "$1" >"$f"; echo "$f"; }

TASK_A="- [ ] T99 — do the thing"
TASK_B="- [ ] T100 — a different thing"

reset_state() {
  LOOP_SPIRAL_TASK=""; LOOP_SPIRAL_HANG_COUNT=0; LOOP_SPIRAL_FAIL_COUNT=0
  LOOP_SPIRAL_DECLARED=0; LOOP_LEVEL_ACTION=none
  PRIME_ITER_REASON=""; PRIME_RESCUE_ATTEMPTED_FOR=""
}

# Mirror the driver's prime_rescue dispatch: on a prime_rescue decision, the driver
# records the attempt (single-shot) so Prime can no longer intervene on this task.
# MUST be called DIRECTLY (never in $(...)) so the rolling LOOP_SPIRAL_* counters
# persist in the parent — read the decision off the ACT global afterwards.
drive() {  # drive <outcome> <task> <hang_limit> <fail_limit>  → sets ACT
  loop_level_action "$1" "$2" "$3" "$4"
  if [[ "$LOOP_LEVEL_ACTION" == "prime_rescue" ]]; then
    prime_rescue_attempted_add "$2"
  fi
  ACT="$LOOP_LEVEL_ACTION"
}

# --- same_task_hang_limit resolution ----------------------------------------
CONFIG="$(mk_cfg '{"loop":{"same_task_hang_limit":2}}')"
[[ "$(resolve_same_task_hang_limit)" == "2" ]] && ok "same_task_hang_limit set → used (2)" \
  || bad "same_task_hang_limit not honored: $(resolve_same_task_hang_limit)"
CONFIG="$(mk_cfg '{"loop":{}}')"
[[ "$(resolve_same_task_hang_limit)" == "2" ]] && ok "same_task_hang_limit unset → default 2" \
  || bad "default same_task_hang_limit not 2: $(resolve_same_task_hang_limit)"

# ===========================================================================
# THE INVARIANT: same_task_hang_limit=2, loop_fail_limit=3, Prime ENABLED.
#   hang, hang, hang → Prime rescue → (Prime fails) hang → auto-skip.
#   auto-skip MUST NOT fire at hang #2 (the §4.6.1 (a) guard).
# ===========================================================================
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":"opus:1","loop_fail_limit":3},"loop":{"same_task_hang_limit":2}}')"
HL="$(resolve_same_task_hang_limit)"   # 2
FL="$(resolve_loop_fail_limit)"        # 3
[[ "$HL" == "2" && "$FL" == "3" ]] && ok "thresholds: same_task_hang_limit=2, loop_fail_limit=3" \
  || bad "thresholds wrong (hang=$HL fail=$FL)"

reset_state
drive hang "$TASK_A" "$HL" "$FL"; a1="$ACT"
drive hang "$TASK_A" "$HL" "$FL"; a2="$ACT"
drive hang "$TASK_A" "$HL" "$FL"; a3="$ACT"
drive hang "$TASK_A" "$HL" "$FL"; a4="$ACT"   # Prime already tried → falls through to auto-skip

[[ "$a1" == "none" ]]         && ok "hang #1 → none"                                  || bad "hang #1 = '$a1' (want none)"
[[ "$a2" == "none" ]]         && ok "hang #2 → none (auto-skip SUPPRESSED — §4.6.1 (a))" || bad "hang #2 = '$a2' (want none — auto-skip pre-empted Prime!)"
[[ "$a3" == "prime_rescue" ]] && ok "hang #3 → prime_rescue (Prime gate FIRST)"        || bad "hang #3 = '$a3' (want prime_rescue)"
[[ "$a4" == "auto_skip" ]]    && ok "hang #4 (Prime failed) → auto_skip"                || bad "hang #4 = '$a4' (want auto_skip)"

# Explicit ordering statement: across the four hangs, auto_skip NEVER appears before
# prime_rescue.
seq="$a1 $a2 $a3 $a4"
[[ "$seq" == "none none prime_rescue auto_skip" ]] \
  && ok "EXACT order: none none prime_rescue auto_skip (Prime before auto-skip)" \
  || bad "order wrong: [$seq]"

# --- FAIL path: Prime gate fires at the 3rd same-task fail (before escalate) -
reset_state
drive fail "$TASK_A" "$HL" "$FL"; f1="$ACT"
drive fail "$TASK_A" "$HL" "$FL"; f2="$ACT"
drive fail "$TASK_A" "$HL" "$FL"; f3="$ACT"
[[ "$f1" == "none" && "$f2" == "none" ]] && ok "fail #1,#2 → none (no give-up yet)" \
  || bad "fail #1/#2 = '$f1'/'$f2' (want none)"
[[ "$f3" == "prime_rescue" ]] && ok "fail #3 → prime_rescue (Prime gate sits BEFORE oracle-escalate/hard-pause)" \
  || bad "fail #3 = '$f3' (want prime_rescue)"

# --- single-shot: a DIFFERENT task still gets its own Prime shot -------------
reset_state
drive hang "$TASK_A" "$HL" "$FL"   # A:1
drive hang "$TASK_A" "$HL" "$FL"   # A:2
drive hang "$TASK_A" "$HL" "$FL"; ra3="$ACT"   # A:3 → prime_rescue (A attempted)
drive hang "$TASK_B" "$HL" "$FL"; rb1="$ACT"   # B:1 (reset) → none
drive hang "$TASK_B" "$HL" "$FL"; rb2="$ACT"   # B:2 → none (still guarded — B not yet Primed)
drive hang "$TASK_B" "$HL" "$FL"; rb3="$ACT"   # B:3 → prime_rescue (B's own shot)
[[ "$ra3" == "prime_rescue" && "$rb3" == "prime_rescue" && "$rb1" == "none" && "$rb2" == "none" ]] \
  && ok "single-shot is per-task: A and B each get their own Prime rescue, B not auto-skipped at hang #2" \
  || bad "per-task single-shot wrong (A3='$ra3' B1='$rb1' B2='$rb2' B3='$rb3')"

# ===========================================================================
# (c) clamp: MAX_CONSECUTIVE_FAILURES must stay ABOVE loop_fail_limit.
# ===========================================================================
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":"opus:1","loop_fail_limit":3}}')"
[[ "$(clamp_max_consecutive_failures 5 3)" == "5" ]] \
  && ok "clamp: healthy MAX=5 > loop_fail_limit=3 → unchanged (5)" \
  || bad "clamp wrongly altered a healthy 5: $(clamp_max_consecutive_failures 5 3)"
[[ "$(clamp_max_consecutive_failures 3 3)" == "4" ]] \
  && ok "clamp: misconfigured MAX=3 == loop_fail_limit=3 → clamped to 4 (loop_fail_limit+1)" \
  || bad "clamp did not raise MAX=3: $(clamp_max_consecutive_failures 3 3)"
[[ "$(clamp_max_consecutive_failures 2 3)" == "4" ]] \
  && ok "clamp: misconfigured MAX=2 < loop_fail_limit=3 → clamped to 4" \
  || bad "clamp did not raise MAX=2: $(clamp_max_consecutive_failures 2 3)"

# clamp is a NO-OP when Prime is DISABLED (don't touch the user's hard-pause knob).
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":false},"loop":{}}')"
[[ "$(clamp_max_consecutive_failures 2 3)" == "2" ]] \
  && ok "clamp: Prime disabled → MAX left untouched (no-op)" \
  || bad "clamp altered MAX while Prime disabled: $(clamp_max_consecutive_failures 2 3)"

# ===========================================================================
# Prime DISABLED → original auto-skip-at-same_task_hang_limit, byte-for-byte.
#   No Prime gate ever; auto_skip fires exactly at same_task_hang_limit (2).
# ===========================================================================
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":false,"profile_name":"opus:1"},"loop":{"same_task_hang_limit":2}}')"
DHL="$(resolve_same_task_hang_limit)"   # 2
DFL="$(resolve_loop_fail_limit)"        # falls back to same_task_hang_limit = 2
reset_state
drive hang "$TASK_A" "$DHL" "$DFL"; d1="$ACT"
drive hang "$TASK_A" "$DHL" "$DFL"; d2="$ACT"
[[ "$d1" == "none" ]]      && ok "Prime disabled: hang #1 → none" || bad "disabled hang #1 = '$d1'"
[[ "$d2" == "auto_skip" ]] && ok "Prime disabled: hang #2 → auto_skip at same_task_hang_limit (pre-Prime behaviour)" \
  || bad "disabled hang #2 = '$d2' (want auto_skip — pre-Prime behaviour broken)"
# Confirm NO prime_rescue ever appears with Prime disabled.
[[ "$d1" != "prime_rescue" && "$d2" != "prime_rescue" ]] \
  && ok "Prime disabled: prime_rescue NEVER fires (master kill switch)" \
  || bad "prime_rescue leaked while disabled"

# auto_skip_allowed truthiness directly: disabled → always allowed.
auto_skip_allowed "$TASK_A" && ok "auto_skip_allowed=true when Prime disabled (collapses to original)" \
  || bad "auto_skip_allowed=false when Prime disabled"

# enabled + resolvable + not-tried → suppressed (NOT allowed).
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":"opus:1"}}')"
reset_state
auto_skip_allowed "$TASK_A" && bad "auto_skip_allowed=true while Prime can still intervene" \
  || ok "auto_skip_allowed=false while Prime can still intervene (suppressed §4.6.1 (a))"
prime_rescue_attempted_add "$TASK_A"
auto_skip_allowed "$TASK_A" && ok "auto_skip_allowed=true once Prime already tried this task" \
  || bad "auto_skip_allowed still false after Prime tried the task"

# enabled but NO resolvable profile → prime can't intervene → allowed.
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":null}}')"
reset_state
auto_skip_allowed "$TASK_A" && ok "auto_skip_allowed=true when enabled but no resolvable profile (degrade)" \
  || bad "auto_skip_allowed=false when no profile resolves"

# ===========================================================================
# Structural: driver wiring (Prime gate FIRST, the guard, the startup clamp).
# ===========================================================================
grep -q 'loop_level_action' "$LOOP_INNER" \
  && ok "driver consults loop_level_action (ordered give-up gate)" \
  || bad "driver does not call loop_level_action"
# The prime_rescue branch must be evaluated BEFORE the auto_skip branch in the driver.
prime_ln="$(grep -nF 'LOOP_LEVEL_ACTION" == "prime_rescue"' "$LOOP_INNER" | head -1 | cut -d: -f1)"
skip_ln="$(grep -nF 'LOOP_LEVEL_ACTION" == "auto_skip"' "$LOOP_INNER" | head -1 | cut -d: -f1)"
if [[ "$prime_ln" =~ ^[0-9]+$ && "$skip_ln" =~ ^[0-9]+$ && "$prime_ln" -lt "$skip_ln" ]]; then
  ok "driver evaluates the prime_rescue branch BEFORE the auto_skip branch (§4.6.1 (b))"
else
  bad "driver branch order wrong (prime@${prime_ln:-?} skip@${skip_ln:-?})"
fi
grep -q 'clamp_max_consecutive_failures' "$LOOP_INNER" \
  && ok "driver applies the MAX_CONSECUTIVE_FAILURES clamp (§4.6.1 (c))" \
  || bad "driver does not apply the clamp"
grep -q 'auto_skip_allowed' "$LOOP_INNER" \
  && ok "auto_skip_allowed guard is present in the driver source" \
  || bad "auto_skip_allowed guard missing"
# The whole give-up block stays gated on the master kill switch.
grep -qE 'if loop_prime_enabled; then' "$LOOP_INNER" \
  && ok "loop-level block remains gated on loop_prime_enabled (disabled = pre-Prime)" \
  || bad "loop-level block not gated on loop_prime_enabled"

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
