#!/usr/bin/env bash
# Script test for Oracle Prime PRD T5 — "Takeover + handback via switch_profile".
#
# Sources ralph_runner_openhands.sh as a library (RALPH_OH_RUNNER_LIB=1) and
# drives the takeover/handback functions through a curl DOUBLE that records every
# POST (method + url + body) — no network, no MCP.
#
# Asserts (§4.2/§4.3/§4.4):
#   1. Takeover POST carries the PRIME profile; the takeover briefing follows the
#      switch (correct order); detection is suspended (OH_PRIME_ACTIVE=1).
#   2. Handback POST carries the WORKER profile; the resume briefing follows the
#      switch; detection re-enabled (OH_PRIME_ACTIVE=0).
#   3. RALPH_PRIME_HANDBACK: sentinel is parsed (summary extracted) and ignored
#      when absent.
#   4. The prime_max_rounds backstop fires a forced handback.
#   5. A failed switch_profile degrades to the advisory (no takeover briefing,
#      OH_PRIME_ACTIVE stays 0).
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
# Records "METHOD URL DATA" (one line per call) to $DOUBLE_LOG and emits a body
# + status that mimics curl's `-w '\n%{http_code}'` shape. Status from
# $DOUBLE_STATUS (default 200).
DOUBLE="$(mktemp -t ralph-OpenHandApp-iter005-curl.XXXXXX)"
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

DOUBLE_LOG="$(mktemp -t ralph-OpenHandApp-iter005-log.XXXXXX)"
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
CONV="conv-xyz"

reset_log() { : > "$DOUBLE_LOG"; }
log_line()  { sed -n "${1}p" "$DOUBLE_LOG"; }

echo "== §4.2 takeover: switch carries PRIME profile, briefing follows =="
OH_SPIRAL_THRESHOLD=3
OH_PRIME_ENABLED=true
OH_PRIME_PROFILE="opus-prime"
OH_WORKER_PROFILE="cheap-worker"
OH_PRIME_ACTIVE=0
DOUBLE_STATUS=200
reset_log

oh_prime_takeover "$BASE" "$CONV" "opus-prime" "execute_bash|flutter build apk"
TK_RC=$?
L1="$(log_line 1)"; L2="$(log_line 2)"

[[ "$TK_RC" == "0" ]] && ok "takeover returns 0 on success" || bad "takeover rc=$TK_RC"
[[ "$OH_PRIME_ACTIVE" == "1" ]] && ok "detection suspended (OH_PRIME_ACTIVE=1)" \
  || bad "OH_PRIME_ACTIVE not set (=$OH_PRIME_ACTIVE)"
[[ "$L1" == POST*"/switch_profile "* ]] && ok "1st POST is switch_profile" \
  || bad "1st POST not switch_profile: '$L1'"
[[ "$L1" == *'"profile_name":"opus-prime"'* ]] && ok "switch_profile carries PRIME profile" \
  || bad "switch body lacks prime profile: '$L1'"
[[ "$L2" == POST*"/send-message "* ]] && ok "2nd POST is the takeover briefing (send-message)" \
  || bad "2nd POST not send-message: '$L2'"
[[ "$L2" == *"RALPH_PRIME_HANDBACK"* ]] && ok "takeover briefing instructs the handback sentinel" \
  || bad "takeover briefing missing handback instruction: '$L2'"

echo "== §4.3 handback: switch carries WORKER profile, resume briefing follows =="
reset_log
OH_PRIME_ACTIVE=1
oh_prime_handback "$BASE" "$CONV" "cheap-worker" "switched to shorebird release android"
H1="$(log_line 1)"; H2="$(log_line 2)"

[[ "$OH_PRIME_ACTIVE" == "0" ]] && ok "detection re-enabled (OH_PRIME_ACTIVE=0)" \
  || bad "OH_PRIME_ACTIVE not cleared (=$OH_PRIME_ACTIVE)"
[[ "$H1" == POST*"/switch_profile "* ]] && ok "1st POST is switch_profile" \
  || bad "1st handback POST not switch_profile: '$H1'"
[[ "$H1" == *'"profile_name":"cheap-worker"'* ]] && ok "switch_profile carries WORKER profile" \
  || bad "handback switch body lacks worker profile: '$H1'"
[[ "$H2" == POST*"/send-message "* ]] && ok "2nd POST is the resume briefing" \
  || bad "2nd handback POST not send-message: '$H2'"
[[ "$H2" == *"handed control back"* ]] && ok "resume briefing tells the worker it's back" \
  || bad "resume briefing wrong: '$H2'"

echo "== §4.3 handback sentinel parsing =="
SUM="$(oh_prime_check_handback $'doing work\nRALPH_PRIME_HANDBACK: fixed the engine hash\nok done')"
RC=$?
[[ "$RC" == "0" && "$SUM" == "fixed the engine hash" ]] \
  && ok "RALPH_PRIME_HANDBACK: summary extracted" \
  || bad "handback parse wrong (rc=$RC sum='$SUM')"
oh_prime_check_handback "no sentinel here, just chatter" >/dev/null
[[ $? -ne 0 ]] && ok "no sentinel → return 1 (no handback)" \
  || bad "false handback detected"

echo "== §4.3 max-rounds backstop fires a forced handback =="
OH_PRIME_MAX_ROUNDS=3
OH_PRIME_ACTIVE=1
OH_PRIME_ROUNDS=0
A1="$(jq -nc '{id:"r1",source:"agent",kind:"ActionEvent",tool_name:"execute_bash",action:{command:"flutter build apk"}}')"
A2="$(jq -nc '{id:"r2",source:"agent",kind:"ActionEvent",tool_name:"execute_bash",action:{command:"flutter build apk"}}')"
A3="$(jq -nc '{id:"r3",source:"agent",kind:"ActionEvent",tool_name:"execute_bash",action:{command:"flutter build apk"}}')"
oh_prime_note_rounds "{\"items\":[$A1,$A2]}"
oh_prime_should_backstop; B2=$?
oh_prime_note_rounds "{\"items\":[$A3]}"
oh_prime_should_backstop; B3=$?
[[ "$OH_PRIME_ROUNDS" == "3" ]] && ok "rounds accumulate across polls (=3)" \
  || bad "round accounting wrong (=$OH_PRIME_ROUNDS)"
[[ "$B2" -ne 0 ]] && ok "no backstop below the cap (2 < 3)" || bad "backstop fired early"
[[ "$B3" -eq 0 ]] && ok "backstop fires at the cap (3 >= 3)" || bad "backstop did not fire at cap"

reset_log
DOUBLE_STATUS=200
oh_prime_handback "$BASE" "$CONV" "cheap-worker" "max-rounds backstop"
FB1="$(log_line 1)"
[[ "$FB1" == *'"profile_name":"cheap-worker"'* && "$OH_PRIME_ACTIVE" == "0" ]] \
  && ok "forced handback switches back to WORKER + clears active" \
  || bad "forced handback wrong (line='$FB1' active=$OH_PRIME_ACTIVE)"

echo "== §4.4 failed switch_profile degrades to advisory =="
reset_log
DOUBLE_STATUS=404           # e.g. prime profile deleted / 409 sandbox not RUNNING
OH_PRIME_ACTIVE=0
oh_prime_takeover "$BASE" "$CONV" "missing-prime" "execute_bash|flutter build apk"
ADV_RC=$?
ADV1="$(log_line 1)"; ADV2="$(log_line 2)"
[[ "$ADV_RC" -ne 0 ]] && ok "takeover returns non-zero on switch failure" \
  || bad "takeover masked switch failure (rc=$ADV_RC)"
[[ "$OH_PRIME_ACTIVE" == "0" ]] && ok "Prime NOT activated on switch failure" \
  || bad "Prime wrongly activated despite switch failure"
[[ "$ADV1" == POST*"/switch_profile "* ]] && ok "switch_profile was attempted" \
  || bad "switch_profile not attempted: '$ADV1'"
[[ "$ADV2" == POST*"/send-message "* && "$ADV2" == *"reconsider"* ]] \
  && ok "advisory turn injected (pre-Prime fallback)" \
  || bad "advisory not injected: '$ADV2'"
grep -q "RALPH_PRIME_HANDBACK" "$DOUBLE_LOG" \
  && bad "takeover briefing leaked despite failed switch" \
  || ok "no takeover briefing sent on failed switch"

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
