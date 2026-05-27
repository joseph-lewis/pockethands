#!/usr/bin/env bash
# test_ralph_oh_runner_integration.sh — integration test (PRD §10.2)
# ------------------------------------------------------------------------------
# End-to-end test for the openhands-conversation runner. Unlike the T-B1..T-B8
# unit tests (which stub curl via $RALPH_OH_CURL_BIN), this test stands up a
# REAL fake OpenHands HTTP server (tests/scripts/fake_oh_server.py, stdlib only)
# and drives the REAL ralph_runner_openhands.sh against it over real curl /
# sockets. It then applies the loop driver's OWN marker-extraction contract
# (the exact grep from _loop_inner.sh run_one_iter) to write exit_marker.txt,
# and asserts RALPH_ITER_OK lands there.
#
# Per PRD §10.2 the fixture is described as a "docker-compose fixture", but
# there is no existing docker harness in this repo and docker spin-up is a
# loop-budget hang hazard (see .ralph/guardrails.md "Long-running command
# hazards"). A stdlib python http.server achieves the identical goal — a fake
# OH server that responds to the three endpoints with scripted answers ending
# in RALPH_ITER_OK — with zero deps and no hang risk.
#
# Run: bash tests/scripts/test_ralph_oh_runner_integration.sh
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
RUNNER="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh"
DRIVER="$REPO_ROOT/.cursor/skills/ralph/scripts/_loop_inner.sh"
FAKE_SERVER="$SCRIPT_DIR/fake_oh_server.py"

PASS=0
FAIL=0
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL+1)); }
ok()   { echo "PASS: $*";        PASS=$((PASS+1)); }

[ -f "$RUNNER" ]      || { echo "FATAL: runner not found: $RUNNER" >&2; exit 2; }
[ -f "$DRIVER" ]      || { echo "FATAL: loop driver not found: $DRIVER" >&2; exit 2; }
[ -f "$FAKE_SERVER" ] || { echo "FATAL: fake server not found: $FAKE_SERVER" >&2; exit 2; }
command -v jq      >/dev/null || { echo "FATAL: jq required" >&2; exit 2; }
command -v curl    >/dev/null || { echo "FATAL: curl required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "FATAL: python3 required" >&2; exit 2; }

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/oh-int-test.XXXXXX")"
SERVER_PID=""
cleanup() { [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$TMP_ROOT"; }
trap cleanup EXIT

PORT_FILE="$TMP_ROOT/port"
REQ_LOG="$TMP_ROOT/requests.log"
: > "$REQ_LOG"

echo "=== ralph_runner_openhands.sh integration test (§10.2) ==="

# 1) Start the fake OH server on an ephemeral port.
python3 "$FAKE_SERVER" --port-file "$PORT_FILE" --log-file "$REQ_LOG" --marker RALPH_ITER_OK &
SERVER_PID=$!
disown "$SERVER_PID" 2>/dev/null || true  # suppress shell's "Terminated" notice on cleanup

# Wait (≤5s) for the server to bind and report its port.
PORT=""
for _ in $(seq 1 50); do
  if [[ -s "$PORT_FILE" ]]; then PORT="$(cat "$PORT_FILE")"; break; fi
  sleep 0.1
done
if [[ -z "$PORT" ]]; then
  fail "fake OH server never reported a port"
  echo "----------------------------------------------------------"
  echo "Passed: $PASS   Failed: $FAIL"
  exit 1
fi
BASE="http://127.0.0.1:$PORT"

# Sanity: the server answers /api/health.
if curl -sS -m 5 "$BASE/api/health" >/dev/null; then
  ok "fake OH server is live on $BASE"
else
  fail "fake OH server did not answer /api/health on $BASE"
fi

# 2) Build a temp workspace shaped like a real Ralph loop iter dir.
WS="$TMP_ROOT/ws"
ITER_DIR="$WS/.ralph/iterations/iter-001"
mkdir -p "$WS/.ralph" "$ITER_DIR"
cat > "$WS/.ralph/config.json" <<EOF
{
  "runner": {
    "kind": "openhands-conversation",
    "openhands": {
      "base_url": "$BASE",
      "jwt_env": "RALPH_OH_JWT",
      "profile_name": "default",
      "selected_repository": null,
      "selected_branch": null,
      "conversation_id": null,
      "system_message_suffix": null,
      "poll_interval_sec": 1
    }
  }
}
EOF
echo '{"current_iter":1,"runner_conversation_id":null}' > "$WS/.ralph/state.json"
echo "Implement the first unchecked tracker task." > "$ITER_DIR/prompt.md"

# 3) Drive the REAL runner against the REAL fake server (real curl, real sockets).
#    No $RALPH_OH_CURL_BIN override here — that is the whole point vs the unit tests.
AGENT_LOG="$ITER_DIR/agent.log"
RALPH_OH_JWT="integration-jwt-xyz" \
  bash "$RUNNER" \
    --prompt-file "$ITER_DIR/prompt.md" \
    --workspace "$WS" \
    --idle-timeout-sec 10 \
    --total-timeout-sec 30 \
    --verbose > "$AGENT_LOG" 2>&1
RUNNER_RC=$?

# 4) Apply the loop driver's marker-extraction + exit_marker.txt write verbatim.
#    Mirrors _loop_inner.sh run_one_iter (asserted still-in-sync below).
marker="$(grep -oE 'RALPH_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)' "$AGENT_LOG" | tail -1 || true)"
[[ -z "$marker" ]] && marker="RALPH_UNKNOWN"
echo "$marker" > "$ITER_DIR/exit_marker.txt"

# --- assertions ---------------------------------------------------------------

# A: the end-to-end run wrote RALPH_ITER_OK into exit_marker.txt.
if [[ "$(cat "$ITER_DIR/exit_marker.txt")" == "RALPH_ITER_OK" ]]; then
  ok "loop driver marker-extraction wrote RALPH_ITER_OK to exit_marker.txt"
else
  fail "exit_marker.txt='$(cat "$ITER_DIR/exit_marker.txt")' (want RALPH_ITER_OK); rc=$RUNNER_RC; log=$(tr '\n' '|' <"$AGENT_LOG")"
fi

# B: the runner actually hit the create + events endpoints over the wire.
if grep -q 'POST /api/v1/app-conversations' "$REQ_LOG" \
   && grep -qE 'GET /api/v1/conversation/.*/events/search' "$REQ_LOG"; then
  ok "runner hit create + events endpoints over real HTTP"
else
  fail "expected create + events requests; got: $(tr '\n' ';' <"$REQ_LOG")"
fi

# C: the conversation_id from the create response was persisted into config.json.
cfg_id="$(jq -r '.runner.openhands.conversation_id // empty' "$WS/.ralph/config.json")"
if [[ "$cfg_id" == "conv-int-001" ]]; then
  ok "create response conversation_id persisted into config.json"
else
  fail "config.json conversation_id='$cfg_id' (want conv-int-001)"
fi

# D: ...and mirrored into state.json (PRD §6.2 / §8.4).
state_id="$(jq -r '.runner_conversation_id // empty' "$WS/.ralph/state.json")"
if [[ "$state_id" == "conv-int-001" ]]; then
  ok "create response conversation_id mirrored into state.json"
else
  fail "state.json runner_conversation_id='$state_id' (want conv-int-001)"
fi

# E: the regex this test mirrors still matches the real loop driver. If the
#    driver's marker grep changes, this fails loudly so the test gets updated.
if grep -q "grep -oE 'RALPH_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)'" "$DRIVER"; then
  ok "marker-extraction is in sync with _loop_inner.sh run_one_iter"
else
  fail "loop driver marker regex changed — update this test to match _loop_inner.sh"
fi

echo "----------------------------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL GREEN: integration §10.2"
