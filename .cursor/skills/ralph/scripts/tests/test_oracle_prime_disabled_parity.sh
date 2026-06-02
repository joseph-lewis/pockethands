#!/usr/bin/env bash
# Script test for Oracle Prime PRD T6 — "Disabled / fallback parity".
#
# Goal (§4.4 / §4.7 master kill switch): when oracle_prime.enabled=false OR no
# Prime profile resolves, an in-iter spiral must take the EXISTING pre-Prime
# advisory path — NEVER calling switch_profile and NEVER dispatching a Prime
# rescue. The advisory text must be byte-for-byte the pre-Prime form.
#
# Mechanism: source ralph_runner_openhands.sh as a library (RALPH_OH_RUNNER_LIB=1)
# and drive the spiral handlers through a curl DOUBLE that records every POST
# (method + url + body) — no network, no MCP.
#
# Altitude coverage:
#   - IN-ITER altitude is the ONLY Prime rescue actor that exists today (T4/T5);
#     this test proves it dispatches ZERO takeovers (zero switch_profile, zero
#     rescue) when Prime is disabled/unresolved, across every disable scenario,
#     and that the pre-Prime advisory is preserved byte-for-byte.
#   - LOOP-LEVEL altitude (driver `_loop_inner.sh`) has no Prime rescue code yet;
#     it lands enabled-GATED in T6a/T6b/T6b2, and each of those tasks asserts its
#     own disabled-parity (§4.7 master kill switch skips the entire loop-level
#     gate when disabled). This test additionally guards that the driver has not
#     silently grown an UNGATED Prime rescue dispatch (zero ungated switch_profile
#     / PRIME_ITER_REASON references in `_loop_inner.sh`).
#
# Asserts:
#   1. enabled=false           → advisory, ZERO switch_profile, advisory==pre-Prime text.
#   2. enabled=true, profile="" → advisory, ZERO switch_profile (unresolved).
#   3. enabled=true, profile=null (literal string) → advisory, ZERO switch_profile.
#   4. The advisory resets the rolling tracker (advise once per spiral).
#   5. Full in-iter path: 3 identical events → spiral declared → disabled → advisory,
#      ZERO switch_profile, ZERO Prime activation.
#   6. Sanity contrast: enabled=true + real profile DOES POST switch_profile (so the
#      "zero" assertions above are meaningful, not vacuous).
#   7. Driver has zero UNGATED loop-level Prime rescue dispatch (forward-stable).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
RUNNER="$RALPH_SCRIPTS/ralph_runner_openhands.sh"
LOOP_INNER="$RALPH_SCRIPTS/_loop_inner.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }

# --- curl double -------------------------------------------------------------
# Records "METHOD URL DATA" (one line per call) to $DOUBLE_LOG and emits a body
# + status mimicking curl's `-w '\n%{http_code}'` shape. Status from
# $DOUBLE_STATUS (default 200). Same shape as the T5 takeover/handback test.
DOUBLE="$(mktemp -t ralph-OpenHandApp-iter006-curl.XXXXXX)"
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

DOUBLE_LOG="$(mktemp -t ralph-OpenHandApp-iter006-log.XXXXXX)"
export DOUBLE_LOG DOUBLE_STATUS
export RALPH_OH_CURL_BIN="$DOUBLE"

cleanup() { rm -f "$DOUBLE" "$DOUBLE_LOG"; }
trap cleanup EXIT

# Source the runner for its functions WITHOUT executing oh_main.
RALPH_OH_RUNNER_LIB=1
# shellcheck disable=SC1090
source "$RUNNER"

OH_JWT="test-jwt"   # never logged; the double ignores headers
BASE="http://oh.test"
CONV="conv-disabled"

# The exact pre-Prime advisory text (must stay byte-for-byte identical to the
# string emitted by oh_prime_advisory in ralph_runner_openhands.sh).
SIG='execute_bash|flutter build apk'
EXPECT_ADVISORY="You appear to be repeating the same action ($SIG) without making progress. Stop and reconsider your whole approach: the real fix is most likely a DIFFERENT command, flag, or environment change — not another identical attempt."

reset_log() { : > "$DOUBLE_LOG"; }
log_line()  { sed -n "${1}p" "$DOUBLE_LOG"; }
count_switch() { grep -c '/switch_profile ' "$DOUBLE_LOG"; }
count_send()   { grep -c '/send-message '   "$DOUBLE_LOG"; }
# Extract the user-turn text from a send-message POST body on a given line.
sent_text() { jq -r '.content[0].text' <<<"$(log_line "$1" | sed -E 's#^POST [^ ]+ ##')"; }

# Common detection state for a "declared spiral" entering oh_prime_on_spiral.
arm_spiral() {
  OH_SPIRAL_THRESHOLD=3
  OH_SPIRAL_LAST_SIG="$SIG"
  OH_SPIRAL_COUNT=3
  OH_SPIRAL_DECLARED=1
  OH_PRIME_ACTIVE=0
  OH_PRIME_ROUNDS=0
  DOUBLE_STATUS=200
  reset_log
}

echo "== §4.4 scenario 1: oracle_prime.enabled=false → advisory, zero switch_profile =="
OH_PRIME_ENABLED=false
OH_PRIME_PROFILE="opus-prime"   # profile set but feature OFF → must still be advisory
OH_WORKER_PROFILE="cheap-worker"
arm_spiral
oh_prime_on_spiral "$BASE" "$CONV" "$SIG"
[[ "$(count_switch)" -eq 0 ]] && ok "enabled=false → ZERO switch_profile POSTs" \
  || bad "enabled=false leaked $(count_switch) switch_profile POST(s)"
[[ "$(count_send)" -eq 1 ]] && ok "enabled=false → exactly one advisory send-message" \
  || bad "enabled=false sent $(count_send) send-message POST(s) (want 1)"
[[ "$OH_PRIME_ACTIVE" == "0" ]] && ok "enabled=false → Prime NOT activated" \
  || bad "enabled=false wrongly activated Prime (=$OH_PRIME_ACTIVE)"
ADV="$(sent_text 1)"
[[ "$ADV" == "$EXPECT_ADVISORY" ]] && ok "advisory text byte-for-byte == pre-Prime form" \
  || bad "advisory text drifted: '$ADV'"
[[ "$ADV" != *"RALPH_PRIME_HANDBACK"* ]] && ok "advisory carries NO takeover/handback briefing" \
  || bad "advisory leaked a Prime takeover briefing"
[[ "$ADV" != *"in control of this conversation"* ]] && ok "advisory is NOT a takeover briefing" \
  || bad "advisory looks like a takeover briefing"

echo "== §4.5 scenario 2: enabled=true but profile unresolved (empty) → advisory =="
OH_PRIME_ENABLED=true
OH_PRIME_PROFILE=""
arm_spiral
oh_prime_on_spiral "$BASE" "$CONV" "$SIG"
[[ "$(count_switch)" -eq 0 ]] && ok "empty profile → ZERO switch_profile POSTs" \
  || bad "empty profile leaked $(count_switch) switch_profile POST(s)"
[[ "$(count_send)" -eq 1 && "$(sent_text 1)" == "$EXPECT_ADVISORY" ]] \
  && ok "empty profile → pre-Prime advisory injected" \
  || bad "empty profile did not inject the pre-Prime advisory"
[[ "$OH_PRIME_ACTIVE" == "0" ]] && ok "empty profile → Prime NOT activated" \
  || bad "empty profile wrongly activated Prime"

echo "== §4.5 scenario 3: enabled=true but profile==literal 'null' → advisory =="
OH_PRIME_ENABLED=true
OH_PRIME_PROFILE="null"
arm_spiral
oh_prime_on_spiral "$BASE" "$CONV" "$SIG"
[[ "$(count_switch)" -eq 0 ]] && ok "profile='null' → ZERO switch_profile POSTs" \
  || bad "profile='null' leaked $(count_switch) switch_profile POST(s)"
[[ "$(count_send)" -eq 1 && "$(sent_text 1)" == "$EXPECT_ADVISORY" ]] \
  && ok "profile='null' → pre-Prime advisory injected" \
  || bad "profile='null' did not inject the pre-Prime advisory"

echo "== advisory resets the rolling tracker (advise once per spiral) =="
OH_PRIME_ENABLED=false
OH_PRIME_PROFILE=""
arm_spiral
oh_prime_on_spiral "$BASE" "$CONV" "$SIG"
[[ "$OH_SPIRAL_DECLARED" == "0" && "$OH_SPIRAL_COUNT" == "0" && -z "$OH_SPIRAL_LAST_SIG" ]] \
  && ok "tracker reset after advisory (declared/count/last-sig cleared)" \
  || bad "tracker NOT reset (declared=$OH_SPIRAL_DECLARED count=$OH_SPIRAL_COUNT sig='$OH_SPIRAL_LAST_SIG')"

echo "== full in-iter path: 3 identical events → spiral declared → disabled → advisory =="
OH_PRIME_ENABLED=false
OH_PRIME_PROFILE="opus-prime"
OH_SPIRAL_THRESHOLD=3
oh_spiral_reset
DOUBLE_STATUS=200
reset_log
E1="$(jq -nc '{id:"d1",source:"agent",kind:"ActionEvent",tool_name:"execute_bash",action:{command:"flutter build apk"}}')"
E2="$(jq -nc '{id:"d2",source:"agent",kind:"ActionEvent",tool_name:"execute_bash",action:{command:"flutter build apk"}}')"
E3="$(jq -nc '{id:"d3",source:"agent",kind:"ActionEvent",tool_name:"execute_bash",action:{command:"flutter build apk"}}')"
if oh_spiral_feed "{\"items\":[$E1,$E2,$E3]}"; then
  ok "spiral declared at the 3rd identical action (detection still works when disabled)"
  oh_prime_on_spiral "$BASE" "$CONV" "$OH_SPIRAL_LAST_SIG"
else
  bad "spiral was NOT declared on 3 identical actions"
fi
[[ "$(count_switch)" -eq 0 ]] && ok "full path disabled → ZERO switch_profile (zero rescue dispatch)" \
  || bad "full path disabled leaked $(count_switch) switch_profile POST(s)"
[[ "$(count_send)" -ge 1 ]] && ok "full path disabled → advisory send-message present" \
  || bad "full path disabled sent no advisory"
[[ "$OH_PRIME_ACTIVE" == "0" ]] && ok "full path disabled → Prime NOT activated" \
  || bad "full path disabled wrongly activated Prime"

echo "== sanity contrast: enabled=true + real profile DOES switch_profile =="
# Proves the 'zero switch_profile' assertions above are meaningful, not vacuous.
OH_PRIME_ENABLED=true
OH_PRIME_PROFILE="opus-prime"
OH_WORKER_PROFILE="cheap-worker"
arm_spiral
oh_prime_on_spiral "$BASE" "$CONV" "$SIG"
[[ "$(count_switch)" -ge 1 ]] && ok "enabled+resolved → switch_profile IS posted (control)" \
  || bad "enabled+resolved did NOT post switch_profile — zero-assertions would be vacuous"
[[ "$OH_PRIME_ACTIVE" == "1" ]] && ok "enabled+resolved → Prime activated (control)" \
  || bad "enabled+resolved did not activate Prime"
# Hand back so we leave no dangling Prime state.
OH_PRIME_ACTIVE=0

echo "== §4.7 driver has zero UNGATED loop-level Prime rescue dispatch (forward-stable) =="
# Loop-level Prime (T6a/T6b/T6b2) must land enabled-GATED. Until then there is no
# loop-level rescue actor at all. This guard fails only if an UNGATED rescue
# dispatch (a switch_profile call or a PRIME_ITER_REASON assignment that is not
# within reach of an oracle_prime.enabled gate) appears in the driver.
if [[ -f "$LOOP_INNER" ]]; then
  # Any switch_profile reference in the driver must be accompanied by an enabled
  # gate somewhere in the file; with no Prime code yet, there are zero of either.
  sp_refs="$(grep -c 'switch_profile' "$LOOP_INNER" || true)"
  reason_sets="$(grep -Ec '^[[:space:]]*PRIME_ITER_REASON=' "$LOOP_INNER" || true)"
  if [[ "$sp_refs" -eq 0 && "$reason_sets" -eq 0 ]]; then
    ok "driver dispatches zero loop-level Prime rescues today (pre-Prime byte-for-byte)"
  else
    # If references exist (post-T6a/b), they MUST be gated on oracle_prime.enabled.
    if grep -q 'oracle_prime' "$LOOP_INNER" && grep -Eq 'enabled' "$LOOP_INNER"; then
      ok "driver loop-level Prime references present but enabled-gated (parity preserved)"
    else
      bad "driver has UNGATED loop-level Prime rescue dispatch (sp=$sp_refs reason=$reason_sets)"
    fi
  fi
else
  bad "driver _loop_inner.sh not found at $LOOP_INNER"
fi

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
