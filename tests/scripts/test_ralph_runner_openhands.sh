#!/usr/bin/env bash
# test_ralph_runner_openhands.sh — unit tests T-B1..T-B8
# ------------------------------------------------------------------------------
# Plain-bash unit tests for ralph_runner_openhands.sh (PRD
# POCKETHANDS_RALPH_MULTI_MODEL_RUNNER §10.1). No real network: curl is replaced
# by tests/scripts/fake_curl.sh (a fixture replayer) via $RALPH_OH_CURL_BIN.
#
#   T-B1  marker grep: clean last-line marker detected; marker+prose NOT.
#   T-B2  JWT-missing pre-flight → "RALPH_BLOCKED: RALPH_OH_JWT not set", exit 0.
#   T-B3  create: id written back into config.json AND state.json.
#   T-B4  resume: with conversation_id set, hits /send-message NOT create.
#   T-B5  poll cursor advancement: 2nd events URL carries 1st response's max ts.
#   T-B6  idle timeout → "RALPH_BLOCKED: idle timeout" quickly.
#   T-B7  sandbox error event → "RALPH_API_OFFLINE: sandbox=error".
#   T-B8  401 from any endpoint → "RALPH_BLOCKED: jwt expired" (NOT api offline).
#
# Run: bash tests/scripts/test_ralph_runner_openhands.sh
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
RUNNER="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh"
FAKE_CURL="$SCRIPT_DIR/fake_curl.sh"

PASS=0
FAIL=0
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL+1)); }
ok()   { echo "PASS: $*";        PASS=$((PASS+1)); }

[ -f "$RUNNER" ]    || { echo "FATAL: runner not found: $RUNNER" >&2; exit 2; }
[ -f "$FAKE_CURL" ] || { echo "FATAL: fake_curl not found: $FAKE_CURL" >&2; exit 2; }
command -v jq >/dev/null || { echo "FATAL: jq required to run these tests" >&2; exit 2; }

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/oh-runner-tests.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

# --- helpers ------------------------------------------------------------------

# mk_ws <conversation_id_json_literal> [poll_interval]
# Creates a temp workspace with .ralph/{config.json,state.json,prompt.md} and a
# fresh STUB_DIR. Echoes:  <workspace>\t<stub_dir>
mk_ws() {
  local conv="$1" poll="${2:-1}"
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
      "profile_name": "default",
      "selected_repository": null,
      "selected_branch": null,
      "conversation_id": $conv,
      "system_message_suffix": null,
      "poll_interval_sec": $poll
    }
  }
}
EOF
  echo '{"current_iter":1,"runner_conversation_id":null}' > "$ws/.ralph/state.json"
  echo "do the thing" > "$ws/.ralph/prompt.md"
  printf '%s\t%s\n' "$ws" "$stub"
}

# run_runner <ws> <stub> [extra runner args...] — stdout captured, env stubbed.
run_runner() {
  local ws="$1" stub="$2"; shift 2
  RALPH_OH_CURL_BIN="$FAKE_CURL" STUB_DIR="$stub" RALPH_OH_JWT="test-jwt-123" \
    bash "$RUNNER" \
      --prompt-file "$ws/.ralph/prompt.md" \
      --workspace "$ws" \
      --idle-timeout-sec 1 \
      --total-timeout-sec 10 \
      "$@" 2>/dev/null
}

last_line() { printf '%s\n' "$1" | awk 'NF{ln=$0} END{print ln}'; }

# --- T-B1: marker detection logic (sourced as a library) ----------------------
test_b1() {
  (
    export RALPH_OH_RUNNER_LIB=1
    # shellcheck disable=SC1090
    source "$RUNNER"
    out="$(oh_detect_marker "$(printf 'Did the work.\nRALPH_ITER_OK')")" || exit 11
    [[ "$out" == "RALPH_ITER_OK" ]] || exit 12
    # marker followed by a later prose line → NOT the clean last line
    if oh_detect_marker "$(printf 'RALPH_ITER_OK\nThanks for reading')"; then exit 13; fi
    # marker with trailing prose on the same line → NOT a whole-line match
    if oh_detect_marker 'RALPH_ITER_OK and then some'; then exit 14; fi
    # trailing whitespace after a clean marker is tolerated
    out2="$(oh_detect_marker "$(printf 'work\nRALPH_ALL_DONE   ')")" || exit 15
    [[ "$out2" == "RALPH_ALL_DONE" ]] || exit 16
    exit 0
  )
  local rc=$?
  if [[ $rc -eq 0 ]]; then
    ok "T-B1 marker grep: clean last-line marker detected, marker+prose rejected"
  else
    fail "T-B1 marker grep (subtest exit code $rc)"
  fi
}

# --- T-B2: JWT-missing pre-flight ---------------------------------------------
test_b2() {
  local line ws stub out
  IFS=$'\t' read -r ws stub < <(mk_ws null)
  # Run with RALPH_OH_JWT explicitly UNSET.
  out="$(RALPH_OH_CURL_BIN="$FAKE_CURL" STUB_DIR="$stub" env -u RALPH_OH_JWT \
        bash "$RUNNER" --prompt-file "$ws/.ralph/prompt.md" --workspace "$ws" \
        --idle-timeout-sec 1 --total-timeout-sec 5 2>/dev/null)"
  local rc=$?
  line="$(last_line "$out")"
  if [[ "$line" == "RALPH_BLOCKED: RALPH_OH_JWT not set" && $rc -eq 0 ]]; then
    ok "T-B2 JWT-missing pre-flight emits RALPH_BLOCKED and exits 0"
  else
    fail "T-B2 expected 'RALPH_BLOCKED: RALPH_OH_JWT not set' exit 0; got rc=$rc line='$line'"
  fi
}

# --- T-B3: create writes conversation_id into config.json + state.json --------
test_b3() {
  local ws stub out cfg_id state_id
  IFS=$'\t' read -r ws stub < <(mk_ws null)
  printf '%s' '{"id":"conv-abc-123","status":"RUNNING"}' > "$stub/create.json"
  # First (and only) events poll returns an assistant message ending in a marker
  # so the runner terminates cleanly right after persisting the id.
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-05-28T01:00:00.000000Z","content":[{"type":"text","text":"done\nRALPH_ITER_OK"}]}]}' > "$stub/events.json"
  out="$(run_runner "$ws" "$stub")"
  cfg_id="$(jq -r '.runner.openhands.conversation_id // empty' "$ws/.ralph/config.json")"
  state_id="$(jq -r '.runner_conversation_id // empty' "$ws/.ralph/state.json")"
  if [[ "$cfg_id" == "conv-abc-123" && "$state_id" == "conv-abc-123" ]]; then
    ok "T-B3 create persists conversation_id into config.json AND state.json"
  else
    fail "T-B3 expected conv-abc-123 in both; config='$cfg_id' state='$state_id'"
  fi
}

# --- T-B4: resume calls /send-message and NOT the create endpoint -------------
test_b4() {
  local ws stub out
  IFS=$'\t' read -r ws stub < <(mk_ws '"existing-conv-77"')
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-05-28T02:00:00.000000Z","content":[{"type":"text","text":"resumed\nRALPH_ITER_OK"}]}]}' > "$stub/events.json"
  out="$(run_runner "$ws" "$stub")"
  if grep -q '|send|' "$stub/calls.log" && ! grep -q '|create|' "$stub/calls.log"; then
    ok "T-B4 resume hits /send-message and never the create endpoint"
  else
    fail "T-B4 calls.log did not match (send present, create absent): $(tr '\n' ';' < "$stub/calls.log")"
  fi
}

# --- T-B5: events poll cursor advances to prior response's max timestamp ------
test_b5() {
  local ws stub out second_events_url
  IFS=$'\t' read -r ws stub < <(mk_ws '"conv-cursor"')
  # First poll: two events; max timestamp is the LATER one. No marker yet.
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-05-28T03:00:01.000000Z","content":[{"type":"text","text":"step 1"}]},{"event_type":"message","role":"assistant","timestamp":"2026-05-28T03:00:09.000000Z","content":[{"type":"text","text":"step 2"}]}]}' > "$stub/events.1.json"
  # Second poll: marker → runner exits.
  printf '%s' '{"events":[{"event_type":"message","role":"assistant","timestamp":"2026-05-28T03:00:20.000000Z","content":[{"type":"text","text":"finishing\nRALPH_ITER_OK"}]}]}' > "$stub/events.2.json"
  out="$(run_runner "$ws" "$stub")"
  # The 2nd events call's URL must carry the max ts from the 1st response.
  second_events_url="$(grep '|events|' "$stub/calls.log" | sed -n '2p')"
  if [[ "$second_events_url" == *"timestamp__gte=2026-05-28T03:00:09"* ]]; then
    ok "T-B5 second events poll advances cursor to prior max timestamp"
  else
    fail "T-B5 second events URL lacked the max ts; got: '$second_events_url'"
  fi
}

# --- T-B6: idle timeout -------------------------------------------------------
test_b6() {
  local ws stub out line start end elapsed
  IFS=$'\t' read -r ws stub < <(mk_ws '"conv-idle"' 1)
  # events.json absent → fake_curl returns {"events":[]} forever → never resets idle.
  start="$(date +%s)"
  out="$(run_runner "$ws" "$stub")"
  end="$(date +%s)"
  elapsed=$(( end - start ))
  line="$(last_line "$out")"
  if [[ "$line" == "RALPH_BLOCKED: idle timeout" && $elapsed -le 8 ]]; then
    ok "T-B6 idle timeout fires (${elapsed}s) with RALPH_BLOCKED: idle timeout"
  else
    fail "T-B6 expected 'RALPH_BLOCKED: idle timeout' within 8s; got line='$line' elapsed=${elapsed}s"
  fi
}

# --- T-B7: sandbox error event → API offline ---------------------------------
test_b7() {
  local ws stub out line
  IFS=$'\t' read -r ws stub < <(mk_ws '"conv-sandbox"')
  printf '%s' '{"events":[{"event_type":"sandbox","status":"error","timestamp":"2026-05-28T04:00:00.000000Z"}]}' > "$stub/events.json"
  out="$(run_runner "$ws" "$stub")"
  line="$(last_line "$out")"
  if [[ "$line" == "RALPH_API_OFFLINE: sandbox=error" ]]; then
    ok "T-B7 sandbox error event classifies as RALPH_API_OFFLINE"
  else
    fail "T-B7 expected 'RALPH_API_OFFLINE: sandbox=error'; got '$line'"
  fi
}

# --- T-B8: 401 → jwt expired (NOT api offline) --------------------------------
test_b8() {
  local ws stub out line
  IFS=$'\t' read -r ws stub < <(mk_ws null)
  echo "401" > "$stub/create.status"
  printf '%s' '{"error":"unauthorized"}' > "$stub/create.json"
  out="$(run_runner "$ws" "$stub")"
  line="$(last_line "$out")"
  if [[ "$line" == "RALPH_BLOCKED: jwt expired" ]]; then
    ok "T-B8 401 from create endpoint classifies as RALPH_BLOCKED: jwt expired"
  else
    fail "T-B8 expected 'RALPH_BLOCKED: jwt expired'; got '$line'"
  fi
}

echo "=== ralph_runner_openhands.sh unit tests (T-B1..T-B8) ==="
test_b1
test_b2
test_b3
test_b4
test_b5
test_b6
test_b7
test_b8
echo "----------------------------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL GREEN: T-B1..T-B8"
