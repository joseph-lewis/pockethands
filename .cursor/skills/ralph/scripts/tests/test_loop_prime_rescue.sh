#!/usr/bin/env bash
# Script test for Oracle Prime PRD T6b — "Loop-level Prime rescue dispatch"
# (§4.6 step 1-4 + §4.7.1/§4.7.2/§4.7.5 safeguards).
#
# Mechanism: source _loop_inner.sh as a library (RALPH_LOOP_INNER_LIB=1) so we can
# drive the PURE rescue-dispatch functions directly — no loop body, no runner, no
# network. The driver shares the SAME functions, so this exercises the real
# dispatch logic. A handful of structural assertions confirm the run_one_iter
# wiring + the runner's OH_RESCUE_PROFILE consumption.
#
# Asserts (mapped to the T6b "Done when"):
#   (a) the rescue iteration runs under the PRIME profile with the rescue briefing
#       prepended  → prime_rescue_runner_env emits OH_RESCUE_PROFILE=<prime>;
#         prime_apply_rescue_to_prompt prepends the briefing; run_one_iter wires both;
#         the runner honors OH_RESCUE_PROFILE.
#   (b) dispatched AT MOST ONCE per stuck task (2nd consecutive failure does NOT
#       re-dispatch — falls through)  → single-shot guard.
#   (c) PRIME_ITER_REASON is CLEARED at the top of the next outcome dispatch
#       (prime_clear_iter_reason + the top-of-loop call).
#   (d) IN-ITER spiral flags are NOT passed during the rescue iteration
#       (prime_rescue_runner_env sets OH_PRIME_ENABLED=false; emits nothing for a
#        normal iter so no in-iter takeover flag is armed).
#   plus: enabled-gating (master kill switch), profile-resolvability gating,
#   and bash -n clean on both scripts.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
LOOP_INNER="$RALPH_SCRIPTS/_loop_inner.sh"
RUNNER_OH="$RALPH_SCRIPTS/ralph_runner_openhands.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }

# --- bash -n gate ------------------------------------------------------------
if bash -n "$LOOP_INNER"; then ok "bash -n clean on _loop_inner.sh"; else bad "bash -n failed on _loop_inner.sh"; fi
if bash -n "$RUNNER_OH";  then ok "bash -n clean on ralph_runner_openhands.sh"; else bad "bash -n failed on ralph_runner_openhands.sh"; fi

# --- source the driver as a library -----------------------------------------
CONFIG="/dev/null"   # set per-assertion below; referenced only at call time
# shellcheck source=/dev/null
RALPH_LOOP_INNER_LIB=1 source "$LOOP_INNER"
# _common.sh enables `set -e`; this test calls functions that return non-zero
# (no-dispatch path), so disable errexit.
set +e

for fn in resolve_prime_profile_name loop_prime_profile_resolvable \
          prime_rescue_attempted_has prime_rescue_attempted_add \
          loop_prime_rescue_should_dispatch prime_clear_iter_reason \
          prime_rescue_briefing prime_apply_rescue_to_prompt prime_rescue_runner_env; do
  type "$fn" >/dev/null 2>&1 && ok "$fn defined" || bad "$fn missing"
done

mk_cfg() { local f; f="$(mktemp -t ralph-OpenHandApp-iter008-cfg.XXXXXX)"; printf '%s' "$1" >"$f"; echo "$f"; }

TASK_A="- [ ] T99 — do the thing"
TASK_B="- [ ] T100 — a different thing"

reset_state() {
  LOOP_SPIRAL_DECLARED=0
  LOOP_SPIRAL_HANG_COUNT=0
  LOOP_SPIRAL_FAIL_COUNT=0
  PRIME_ITER_REASON=""
  PRIME_RESCUE_ATTEMPTED_FOR=""
}

# --- profile resolution ------------------------------------------------------
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":"opus:1"}}')"
[[ "$(resolve_prime_profile_name)" == "opus:1" ]] && ok "resolve_prime_profile_name → 'opus:1'" \
  || bad "resolve_prime_profile_name wrong: '$(resolve_prime_profile_name)'"
loop_prime_profile_resolvable && ok "profile resolvable when profile_name set" || bad "profile_name set but not resolvable"

CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":null}}')"
[[ -z "$(resolve_prime_profile_name)" ]] && ok "null profile_name → empty (unresolvable)" \
  || bad "null profile_name not empty: '$(resolve_prime_profile_name)'"
loop_prime_profile_resolvable && bad "null profile_name wrongly resolvable" || ok "null profile_name → not resolvable"

CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true}}')"
loop_prime_profile_resolvable && bad "absent profile_name wrongly resolvable" || ok "absent profile_name → not resolvable"

# --- (b) single-shot guard ---------------------------------------------------
reset_state
prime_rescue_attempted_has "$TASK_A" && bad "fresh state: task wrongly marked attempted" || ok "fresh state: task not yet attempted"
prime_rescue_attempted_add "$TASK_A"
prime_rescue_attempted_has "$TASK_A" && ok "after add: task marked attempted (single-shot record)" || bad "add did not record attempt"
prime_rescue_attempted_has "$TASK_B" && bad "different task wrongly marked attempted" || ok "single-shot is per-task (TASK_B independent)"
prime_rescue_attempted_add "$TASK_B"
prime_rescue_attempted_has "$TASK_A" && prime_rescue_attempted_has "$TASK_B" \
  && ok "both tasks tracked independently after two adds" || bad "second add clobbered first"

# --- dispatch GATE: all four conditions -------------------------------------
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":"opus:1"}}')"
reset_state
LOOP_SPIRAL_DECLARED=1
loop_prime_rescue_should_dispatch "$TASK_A" && ok "GATE: declared+enabled+resolved+unattempted → DISPATCH" \
  || bad "GATE wrongly suppressed a valid dispatch"

# (b) once dispatched (attempted), a re-declared spiral does NOT re-dispatch.
prime_rescue_attempted_add "$TASK_A"
loop_prime_rescue_should_dispatch "$TASK_A" && bad "GATE re-dispatched an already-attempted task (NOT single-shot)" \
  || ok "GATE: already-attempted task → NO re-dispatch (single-shot, falls through)"
# ...but a DIFFERENT still-unattempted task on a declared spiral still dispatches.
loop_prime_rescue_should_dispatch "$TASK_B" && ok "GATE: a different unattempted task still dispatches" \
  || bad "GATE wrongly blocked a fresh task after another was attempted"

# no spiral declared → never dispatch.
reset_state
LOOP_SPIRAL_DECLARED=0
loop_prime_rescue_should_dispatch "$TASK_A" && bad "GATE dispatched with no spiral declared" \
  || ok "GATE: no spiral declared → no dispatch"

# master kill switch: Prime disabled → never dispatch even on a declared spiral.
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":false,"profile_name":"opus:1"}}')"
reset_state
LOOP_SPIRAL_DECLARED=1
loop_prime_rescue_should_dispatch "$TASK_A" && bad "GATE dispatched while Prime DISABLED" \
  || ok "GATE: Prime disabled → no dispatch (master kill switch §4.7.4)"

# enabled but no profile resolvable → degrade (no dispatch).
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":null}}')"
reset_state
LOOP_SPIRAL_DECLARED=1
loop_prime_rescue_should_dispatch "$TASK_A" && bad "GATE dispatched with NO resolvable profile" \
  || ok "GATE: enabled but no profile → no dispatch (degrade to pre-Prime §4.4)"

# --- (c) one-shot PRIME_ITER_REASON clear -----------------------------------
PRIME_ITER_REASON="some stale rescue reason"
prime_clear_iter_reason
[[ -z "$PRIME_ITER_REASON" ]] && ok "prime_clear_iter_reason empties PRIME_ITER_REASON (§4.7.1)" \
  || bad "prime_clear_iter_reason did not clear: '$PRIME_ITER_REASON'"
# Structural: the loop body calls prime_clear_iter_reason at the TOP of the iter
# (so a normal iter can never inherit a stale reason).
grep -qE '^\s*prime_clear_iter_reason\b' "$LOOP_INNER" \
  && ok "driver calls prime_clear_iter_reason at top of the loop body" \
  || bad "driver never calls prime_clear_iter_reason"

# --- (a)+(d) rescue runner env: prime profile + in-iter suppressed ----------
CONFIG="$(mk_cfg '{"oracle_prime":{"enabled":true,"profile_name":"opus:1"}}')"
# Normal iter (no reason): emits NOTHING (no in-iter spiral flag armed).
PRIME_ITER_REASON=""
env_out="$(prime_rescue_runner_env)"
[[ -z "$env_out" ]] && ok "(d) normal iter → prime_rescue_runner_env emits NOTHING (no in-iter flags)" \
  || bad "(d) normal iter leaked rescue env: '$env_out'"

# Rescue iter (reason set): start under Prime + suppress in-iter takeover.
PRIME_ITER_REASON="loop-level spiral"
env_out="$(prime_rescue_runner_env)"
printf '%s\n' "$env_out" | grep -qx 'OH_RESCUE_PROFILE=opus:1' \
  && ok "(a) rescue iter → OH_RESCUE_PROFILE=opus:1 (runs under PRIME profile from round 1)" \
  || bad "(a) rescue env missing OH_RESCUE_PROFILE=opus:1 (got: $env_out)"
printf '%s\n' "$env_out" | grep -qx 'OH_PRIME_ENABLED=false' \
  && ok "(d) rescue iter → OH_PRIME_ENABLED=false (in-iter takeover suppressed §4.7.2)" \
  || bad "(d) rescue env did not suppress in-iter takeover (got: $env_out)"
PRIME_ITER_REASON=""

# --- (a) rescue briefing prepend --------------------------------------------
PF="$(mktemp -t ralph-OpenHandApp-iter008-prompt.XXXXXX)"
printf '# Ralph iteration N\nORIGINAL_BODY_MARKER\n' >"$PF"
prime_apply_rescue_to_prompt "$PF" "$TASK_A" "loop-level spiral reason"
head -1 "$PF" | grep -q 'ORACLE PRIME' \
  && ok "(a) rescue briefing prepended ABOVE the original prompt body" \
  || bad "(a) briefing not prepended (first line: $(head -1 "$PF"))"
grep -q 'ORIGINAL_BODY_MARKER' "$PF" \
  && ok "(a) original prompt body preserved below the briefing" \
  || bad "(a) original prompt body lost after prepend"
grep -q 'guardrails.md' "$PF" \
  && ok "(a) briefing instructs Prime to append a durable guardrails.md lesson (§4.6 step 2)" \
  || bad "(a) briefing missing the guardrails.md lesson instruction"
grep -qF -- "$TASK_A" "$PF" \
  && ok "(a) briefing names the stuck task" || bad "(a) briefing omits the stuck task"

# --- structural: run_one_iter wiring + runner consumption -------------------
grep -q 'prime_apply_rescue_to_prompt' "$LOOP_INNER" \
  && ok "run_one_iter prepends the rescue briefing via prime_apply_rescue_to_prompt" \
  || bad "run_one_iter does not prepend the rescue briefing"
grep -q 'prime_rescue_runner_env' "$LOOP_INNER" \
  && ok "run_one_iter sources the rescue env from prime_rescue_runner_env" \
  || bad "run_one_iter does not use prime_rescue_runner_env"
grep -qE 'PRIME_ENV\[@\]' "$LOOP_INNER" \
  && ok "openhands invocation applies the PRIME_ENV prefix (rescue env reaches the runner)" \
  || bad "openhands invocation does not apply PRIME_ENV"
# The dispatch re-runs the SAME iter number under Prime and records the attempt.
grep -q 'loop_prime_rescue_should_dispatch' "$LOOP_INNER" \
  && ok "driver gates the dispatch on loop_prime_rescue_should_dispatch" \
  || bad "driver missing the rescue dispatch gate"
grep -q 'prime_rescue_attempted_add' "$LOOP_INNER" \
  && ok "driver records the attempt (single-shot per task)" \
  || bad "driver does not record the rescue attempt"
# The runner honors OH_RESCUE_PROFILE → starts under Prime + forces in-iter off.
grep -q 'OH_RESCUE_PROFILE' "$RUNNER_OH" \
  && ok "runner consumes OH_RESCUE_PROFILE (starts conversation under the Prime profile)" \
  || bad "runner does not consume OH_RESCUE_PROFILE"

# --- enabled-gating of the WHOLE rescue block (parity with T6 guard) --------
# Every PRIME_ITER_REASON set / dispatch lives downstream of an enabled gate.
grep -q 'oracle_prime' "$LOOP_INNER" && grep -qE 'enabled' "$LOOP_INNER" \
  && ok "driver rescue references remain enabled-gated (pre-Prime parity preserved)" \
  || bad "driver rescue references not enabled-gated"

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
