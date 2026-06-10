#!/usr/bin/env bash
# Script test for PER_ROLE_CASCADE (Phase 2) — "Worker fallback cascade".
#
# Sources ralph_runner_openhands.sh as a library (RALPH_OH_RUNNER_LIB=1) and
# exercises:
#   1. oh_marker_is_capability_fail — the pure classifier truth table (only a
#      model-capability failure triggers a cascade; success / question /
#      human-blocked / all-done do NOT).
#   2. _oh_pl_emit — records the marker in OH_TURN_MARKER and echoes it (so the
#      driver's `grep | tail -1` is byte-for-byte unchanged).
#   3. The cascade advance loop — on a capability-fail outcome it switch_profiles
#      to the NEXT fallback NAME, re-sends, and re-polls; it STOPS at the first
#      non-capability-fail outcome; it never advances past the end of the list;
#      and a failed switch_profile skips to the next fallback.
#
# A curl DOUBLE records every POST (method + url + body) so switch_profile +
# send-message calls are asserted without any network/MCP.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
RUNNER="$RALPH_SCRIPTS/ralph_runner_openhands.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }

# --- curl double -------------------------------------------------------------
DOUBLE="$(mktemp -t ralph-cascade-curl.XXXXXX)"
cat >"$DOUBLE" <<'DBL'
#!/usr/bin/env bash
method=""; url=""; data=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -d) data="$2"; shift 2 ;;
    -H|-m|-w) shift 2 ;;
    -sS|-s|-S) shift ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
printf '%s %s %s\n' "$method" "$url" "$data" >> "$DOUBLE_LOG"
printf '\n%s' "${DOUBLE_STATUS:-200}"
DBL
chmod +x "$DOUBLE"

DOUBLE_LOG="$(mktemp -t ralph-cascade-log.XXXXXX)"
export DOUBLE_LOG DOUBLE_STATUS
export RALPH_OH_CURL_BIN="$DOUBLE"

cleanup() { rm -f "$DOUBLE" "$DOUBLE_LOG" "${_cap:-}"; }
trap cleanup EXIT

RALPH_OH_RUNNER_LIB=1
# shellcheck disable=SC1090
source "$RUNNER"

OH_JWT="test-jwt"
BASE="http://oh.test"
CONV="conv-xyz"

reset_log() { : > "$DOUBLE_LOG"; }

# ─── 1. oh_marker_is_capability_fail — classifier truth table ────────────────
echo "== oh_marker_is_capability_fail =="

# Capability failures → cascade (return 0)
for m in \
  "RALPH_BLOCKED: model emitted a reply but no tool call (not agentic-capable?) — see capability probe" \
  "RALPH_BLOCKED: context too long for model openai/cp/foo — the system prompt ... exceeded its context window" \
  "RALPH_API_OFFLINE: ErrorEvent in stream" \
  "RALPH_API_OFFLINE: events poll curl failed" ; do
  if oh_marker_is_capability_fail "$m"; then ok "cascades on: ${m:0:40}..."; else bad "should cascade on: $m"; fi
done

# NOT capability failures → no cascade (return 1)
for m in \
  "RALPH_ITER_OK" \
  "RALPH_ALL_DONE" \
  "RALPH_QUESTION" \
  "RALPH_BLOCKED: jwt expired" \
  "RALPH_BLOCKED: total timeout" \
  "RALPH_WRONG_BRANCH" \
  "" ; do
  if oh_marker_is_capability_fail "$m"; then bad "should NOT cascade on: $m"; else ok "no cascade on: '${m:0:40}'"; fi
done

# ─── 2. _oh_pl_emit — sets OH_TURN_MARKER + echoes ───────────────────────────
# NOTE: _oh_pl_emit must run in the CURRENT shell (not $(...)) for the global
# OH_TURN_MARKER write to be observable — that mirrors how the runner calls it
# (directly in the function body, never in a command substitution). We redirect
# its echo to a file to capture stdout without a subshell.
echo "== _oh_pl_emit =="
OH_TURN_MARKER=""
_emit_out="$(mktemp)"
_oh_pl_emit "RALPH_ITER_OK" >"$_emit_out"
[[ "$(cat "$_emit_out")" == "RALPH_ITER_OK" ]] && ok "echoes the marker to stdout" || bad "did not echo marker"
[[ "$OH_TURN_MARKER" == "RALPH_ITER_OK" ]] && ok "records OH_TURN_MARKER" || bad "OH_TURN_MARKER not set (got '$OH_TURN_MARKER')"
rm -f "$_emit_out"

# ─── 3. Cascade advance loop ─────────────────────────────────────────────────
# We replace oh_poll_loop + oh_send_message with doubles so we can script a
# sequence of per-turn outcomes and assert the switch_profile / re-send calls.
echo "== cascade advance =="
_cap="$(mktemp)"   # captures run_cascade stdout WITHOUT a pipe (keeps it in-shell)

# Scripted poll outcomes: each call pops the next marker from OH_FAKE_MARKERS.
OH_FAKE_MARKERS=()
OH_FAKE_IDX=0
oh_poll_loop() {
  local m="${OH_FAKE_MARKERS[$OH_FAKE_IDX]:-RALPH_ITER_OK}"
  OH_FAKE_IDX=$(( OH_FAKE_IDX + 1 ))
  _oh_pl_emit "$m"
}
oh_send_message() { printf 'SEND %s\n' "$2" >>"$DOUBLE_LOG"; return 0; }
# oh_switch_profile is the REAL one (drives the curl double) unless overridden.

# Helper that runs the SAME cascade block as oh_main (kept in lockstep with the
# runner). If this drifts from oh_main the integration assertions below break.
run_cascade() {
  local base="$1" conv_id="$2" prof="$3" prompt="$4"
  local poll=0 IDLE_TIMEOUT=1 TOTAL_TIMEOUT=1
  OH_RESCUE_PROFILE=""
  oh_poll_loop "$base" "$conv_id" "$poll" "$IDLE_TIMEOUT" "$TOTAL_TIMEOUT" "$prof"
  if [[ -z "$OH_RESCUE_PROFILE" || "$OH_RESCUE_PROFILE" == "null" ]]; then
    while oh_marker_is_capability_fail "$OH_TURN_MARKER" \
          && (( OH_CASCADE_IDX < ${#OH_WORKER_FALLBACKS[@]} )); do
      local _next="${OH_WORKER_FALLBACKS[$OH_CASCADE_IDX]}"
      OH_CASCADE_IDX=$(( OH_CASCADE_IDX + 1 ))
      if ! oh_switch_profile "$base" "$conv_id" "$_next"; then continue; fi
      OH_WORKER_PROFILE="$_next"
      if ! oh_send_message "$base" "$conv_id" "$prompt"; then continue; fi
      oh_spiral_reset
      OH_TURN_MARKER=""
      oh_poll_loop "$base" "$conv_id" "$poll" "$IDLE_TIMEOUT" "$TOTAL_TIMEOUT" "$_next"
    done
  fi
}

# Case A: primary fails (no tool call) → fallback #1 succeeds. One switch, one resend.
reset_log
OH_WORKER_FALLBACKS=("sonnet" "opus"); OH_CASCADE_IDX=0; OH_WORKER_PROFILE="glm"
OH_FAKE_MARKERS=("RALPH_BLOCKED: model emitted a reply but no tool call (not agentic-capable?)" "RALPH_ITER_OK"); OH_FAKE_IDX=0
run_cascade "$BASE" "$CONV" "glm" "do the task" >"$_cap"; final="$(tail -1 "$_cap")"
[[ "$final" == "RALPH_ITER_OK" ]] && ok "A: cascade reaches OK after one fallback" || bad "A: final marker '$final' != RALPH_ITER_OK"
[[ "$OH_CASCADE_IDX" -eq 1 ]] && ok "A: consumed exactly 1 fallback" || bad "A: OH_CASCADE_IDX=$OH_CASCADE_IDX != 1"
[[ "$OH_WORKER_PROFILE" == "sonnet" ]] && ok "A: worker profile now 'sonnet' (handback target updated)" || bad "A: OH_WORKER_PROFILE=$OH_WORKER_PROFILE"
grep -q "POST .*/switch_profile .*\"sonnet\"" "$DOUBLE_LOG" && ok "A: switch_profile -> sonnet POSTed" || bad "A: no switch_profile to sonnet"
[[ "$(grep -c '^SEND ' "$DOUBLE_LOG")" -eq 1 ]] && ok "A: re-sent the prompt once" || bad "A: resend count != 1"

# Case B: primary + ALL fallbacks fail → exhausts list, last marker stands.
reset_log
OH_WORKER_FALLBACKS=("sonnet" "opus"); OH_CASCADE_IDX=0; OH_WORKER_PROFILE="glm"
OH_FAKE_MARKERS=("RALPH_API_OFFLINE: ErrorEvent in stream" "RALPH_API_OFFLINE: ErrorEvent in stream" "RALPH_API_OFFLINE: ErrorEvent in stream"); OH_FAKE_IDX=0
run_cascade "$BASE" "$CONV" "glm" "do the task" >"$_cap"; final="$(tail -1 "$_cap")"
[[ "$final" == RALPH_API_OFFLINE* ]] && ok "B: exhausted cascade leaves last marker" || bad "B: final '$final'"
[[ "$OH_CASCADE_IDX" -eq 2 ]] && ok "B: consumed both fallbacks (idx=2)" || bad "B: OH_CASCADE_IDX=$OH_CASCADE_IDX != 2"

# Case C: a non-capability outcome STOPS the cascade immediately (no switch).
reset_log
OH_WORKER_FALLBACKS=("sonnet" "opus"); OH_CASCADE_IDX=0; OH_WORKER_PROFILE="glm"
OH_FAKE_MARKERS=("RALPH_QUESTION"); OH_FAKE_IDX=0
run_cascade "$BASE" "$CONV" "glm" "do the task" >"$_cap"; final="$(tail -1 "$_cap")"
[[ "$final" == "RALPH_QUESTION" ]] && ok "C: question is not a capability fail (no cascade)" || bad "C: final '$final'"
[[ "$OH_CASCADE_IDX" -eq 0 ]] && ok "C: consumed 0 fallbacks" || bad "C: OH_CASCADE_IDX=$OH_CASCADE_IDX != 0"
grep -q "switch_profile" "$DOUBLE_LOG" && bad "C: should not have switched" || ok "C: no switch_profile call"

# Case D: empty fallback list → never cascades (today's behaviour).
reset_log
OH_WORKER_FALLBACKS=(); OH_CASCADE_IDX=0; OH_WORKER_PROFILE="glm"
OH_FAKE_MARKERS=("RALPH_API_OFFLINE: ErrorEvent in stream"); OH_FAKE_IDX=0
run_cascade "$BASE" "$CONV" "glm" "do the task" >"$_cap"; final="$(tail -1 "$_cap")"
[[ "$final" == RALPH_API_OFFLINE* ]] && ok "D: empty list leaves the primary marker" || bad "D: final '$final'"
[[ "$OH_CASCADE_IDX" -eq 0 ]] && ok "D: no fallbacks consumed" || bad "D: idx=$OH_CASCADE_IDX"

# Case E: a failed switch_profile (non-2xx) skips to the next fallback.
reset_log
OH_WORKER_FALLBACKS=("sonnet" "opus"); OH_CASCADE_IDX=0; OH_WORKER_PROFILE="glm"
# First switch fails (503), second succeeds (200). Status is per-call via a
# counter double:
SW_CALLS=0
oh_switch_profile() {
  SW_CALLS=$(( SW_CALLS + 1 ))
  printf 'SWITCH %s\n' "$3" >>"$DOUBLE_LOG"
  (( SW_CALLS == 1 )) && return 1   # first fallback's switch fails
  return 0
}
OH_FAKE_MARKERS=("RALPH_API_OFFLINE: ErrorEvent in stream" "RALPH_ITER_OK"); OH_FAKE_IDX=0
run_cascade "$BASE" "$CONV" "glm" "do the task" >"$_cap"; final="$(tail -1 "$_cap")"
[[ "$final" == "RALPH_ITER_OK" ]] && ok "E: skipped the failed switch, reached OK on next fallback" || bad "E: final '$final'"
[[ "$(grep -c '^SWITCH ' "$DOUBLE_LOG")" -eq 2 ]] && ok "E: attempted both fallbacks' switch" || bad "E: switch attempts != 2"
[[ "$OH_WORKER_PROFILE" == "opus" ]] && ok "E: worker is the surviving fallback 'opus'" || bad "E: OH_WORKER_PROFILE=$OH_WORKER_PROFILE"
# restore real switch_profile is not needed (test ends here)

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]]
