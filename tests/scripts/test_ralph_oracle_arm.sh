#!/usr/bin/env bash
# test_ralph_oracle_arm.sh — T4: the openhands-conversation oracle arm uses the
# ORACLE profile + a DISTINCT conversation id, while the per-iter worker runner
# keeps using the WORKER profile.
# ------------------------------------------------------------------------------
# No real network: curl is replaced by tests/scripts/fake_curl.sh (the shared
# $RALPH_OH_CURL_BIN seam) which now also records each POST body to
# $STUB_DIR/<cat>.body.json so we can assert the `llm_model` that was sent.
#
#   T-O1  oracle create POST carries llm_model = oracle_profile_name ("oracle-opus")
#         AND persists into runner.openhands.oracle_conversation_id, leaving the
#         worker's runner.openhands.conversation_id untouched (distinct ids).
#   T-O2  oracle resume hits /send-message on the ORACLE conversation id (not the
#         worker's), and never the create endpoint.
#   T-O3  the worker runner's create POST still carries the WORKER profile
#         ("worker-cheap") into runner.openhands.conversation_id.
#
# Run: bash tests/scripts/test_ralph_oracle_arm.sh
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ORACLE="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_oracle.sh"
RUNNER="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh"
FAKE_CURL="$SCRIPT_DIR/fake_curl.sh"

PASS=0
FAIL=0
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL+1)); }
ok()   { echo "PASS: $*";        PASS=$((PASS+1)); }

[ -f "$ORACLE" ]    || { echo "FATAL: ralph_oracle.sh not found: $ORACLE" >&2; exit 2; }
[ -f "$RUNNER" ]    || { echo "FATAL: runner not found: $RUNNER" >&2; exit 2; }
[ -f "$FAKE_CURL" ] || { echo "FATAL: fake_curl not found: $FAKE_CURL" >&2; exit 2; }
command -v jq >/dev/null || { echo "FATAL: jq required to run these tests" >&2; exit 2; }

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/oh-oracle-tests.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

# mk_ws <worker_conv_json> <oracle_conv_json> [poll]
# Builds a temp workspace with both profile names + both conversation-id slots.
# Echoes:  <workspace>\t<stub_dir>
mk_ws() {
  local wconv="$1" oconv="$2" poll="${3:-1}"
  local ws stub
  ws="$(mktemp -d "$TMP_ROOT/ws.XXXXXX")"
  stub="$(mktemp -d "$TMP_ROOT/stub.XXXXXX")"
  mkdir -p "$ws/.ralph"
  cat > "$ws/.ralph/config.json" <<EOF
{
  "runner": {
    "kind": "openhands-conversation",
    "openhands": {
      "base_url": "http://stub.local",
      "jwt_env": "RALPH_OH_JWT",
      "profile_name": "worker-cheap",
      "oracle_profile_name": "oracle-opus",
      "selected_repository": null,
      "selected_branch": null,
      "conversation_id": $wconv,
      "oracle_conversation_id": $oconv,
      "system_message_suffix": null,
      "poll_interval_sec": $poll
    }
  },
  "oracle": { "claude_idle_timeout_sec": 2, "claude_total_timeout_sec": 10 }
}
EOF
  echo '{"current_iter":1,"runner_conversation_id":null}' > "$ws/.ralph/state.json"
  printf '# Question\n\nWhich approach?\n\n## Options I considered\n1. A\n2. B\n' \
    > "$ws/.ralph/Q.md"
  printf '%s\t%s\n' "$ws" "$stub"
}

run_oracle() {
  local ws="$1" stub="$2"
  RALPH_OH_CURL_BIN="$FAKE_CURL" STUB_DIR="$stub" RALPH_OH_JWT="test-jwt-123" \
    bash "$ORACLE" "$ws" "$ws/.ralph/Q.md" 2>/dev/null
}

run_runner() {
  local ws="$1" stub="$2"
  printf 'do the thing\n' > "$ws/.ralph/prompt.md"
  RALPH_OH_CURL_BIN="$FAKE_CURL" STUB_DIR="$stub" RALPH_OH_JWT="test-jwt-123" \
    bash "$RUNNER" \
      --prompt-file "$ws/.ralph/prompt.md" \
      --workspace "$ws" \
      --idle-timeout-sec 1 \
      --total-timeout-sec 10 2>/dev/null
}

# --- T-O1: oracle create uses oracle profile + distinct conversation id --------
test_o1() {
  local ws stub model wconv oconv
  IFS=$'\t' read -r ws stub < <(mk_ws '"worker-existing"' null)
  printf '%s' '{"id":"oracle-conv-1","status":"RUNNING"}' > "$stub/create.json"
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-06-01T01:00:00.000000Z","content":[{"type":"text","text":"answer\nRALPH_ORACLE_OK"}]}]}' > "$stub/events.json"
  run_oracle "$ws" "$stub" >/dev/null

  model="$(jq -r '.llm_model // empty' "$stub/create.body.json" 2>/dev/null)"
  wconv="$(jq -r '.runner.openhands.conversation_id // empty' "$ws/.ralph/config.json")"
  oconv="$(jq -r '.runner.openhands.oracle_conversation_id // empty' "$ws/.ralph/config.json")"

  if [[ "$model" == "oracle-opus" ]]; then
    ok "T-O1a oracle create POST carries llm_model=oracle-opus (the oracle profile)"
  else
    fail "T-O1a expected llm_model=oracle-opus in create body; got '$model'"
  fi
  if [[ "$oconv" == "oracle-conv-1" && "$wconv" == "worker-existing" && "$oconv" != "$wconv" ]]; then
    ok "T-O1b oracle id -> oracle_conversation_id; worker conversation_id untouched (distinct)"
  else
    fail "T-O1b expected oracle_conversation_id=oracle-conv-1 & conversation_id=worker-existing; got oconv='$oconv' wconv='$wconv'"
  fi
}

# --- T-O2: oracle resume hits send-message on the ORACLE conversation id -------
test_o2() {
  local ws stub
  IFS=$'\t' read -r ws stub < <(mk_ws '"worker-existing"' '"oracle-existing"')
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-06-01T02:00:00.000000Z","content":[{"type":"text","text":"resumed\nRALPH_ORACLE_OK"}]}]}' > "$stub/events.json"
  run_oracle "$ws" "$stub" >/dev/null
  if grep -q '|send|' "$stub/calls.log" \
     && grep '|send|' "$stub/calls.log" | grep -q 'oracle-existing' \
     && ! grep '|send|' "$stub/calls.log" | grep -q 'worker-existing' \
     && ! grep -q '|create|' "$stub/calls.log"; then
    ok "T-O2 oracle resume sends to the ORACLE conversation id, not the worker's, and never creates"
  else
    fail "T-O2 calls.log mismatch: $(tr '\n' ';' < "$stub/calls.log")"
  fi
}

# --- T-O3: the worker runner still carries the WORKER profile -----------------
test_o3() {
  local ws stub model wconv
  IFS=$'\t' read -r ws stub < <(mk_ws null null)
  printf '%s' '{"id":"worker-conv-1","status":"RUNNING"}' > "$stub/create.json"
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-06-01T03:00:00.000000Z","content":[{"type":"text","text":"done\nRALPH_ITER_OK"}]}]}' > "$stub/events.json"
  run_runner "$ws" "$stub" >/dev/null

  model="$(jq -r '.llm_model // empty' "$stub/create.body.json" 2>/dev/null)"
  wconv="$(jq -r '.runner.openhands.conversation_id // empty' "$ws/.ralph/config.json")"
  if [[ "$model" == "worker-cheap" && "$wconv" == "worker-conv-1" ]]; then
    ok "T-O3 worker runner create POST carries llm_model=worker-cheap -> conversation_id"
  else
    fail "T-O3 expected worker-cheap/worker-conv-1; got model='$model' conv='$wconv'"
  fi
}

echo "=== ralph_oracle.sh oracle-arm unit tests (T4 / T-O1..T-O3) ==="
test_o1
test_o2
test_o3
echo "----------------------------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL GREEN: T-O1..T-O3"
