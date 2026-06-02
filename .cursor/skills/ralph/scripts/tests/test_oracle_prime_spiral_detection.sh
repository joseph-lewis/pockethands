#!/usr/bin/env bash
# Script test for Oracle Prime PRD T4 — "Spiral detection in the poll loop".
#
# Sources ralph_runner_openhands.sh as a library (RALPH_OH_RUNNER_LIB=1) and
# drives the in-iter spiral tracker (oh_event_signature / oh_spiral_feed /
# oh_spiral_reset) directly with synthetic event blobs — no network, no MCP.
#
# Asserts (§4.1):
#   1. Signature derivation: file tools → (tool, path); shell → (tool, cmd[:80]);
#      an action with no stable arg is NOT counted (empty signature).
#   2. A spiral is declared at exactly the 3rd identical (tool,key) action event.
#   3. NOT declared for 2-in-a-row.
#   4. NOT declared for 3 occurrences with a distinct action interleaved.
#   5. The rolling tracker spans poll batches (two feeds accumulate).
#   6. Poll-overlap dedup: re-feeding the same event id does not double-count.
#   7. The threshold is honored (raising it requires more repeats).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
RUNNER="$RALPH_SCRIPTS/ralph_runner_openhands.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }

# Source the runner for its functions WITHOUT executing oh_main.
RALPH_OH_RUNNER_LIB=1
# shellcheck disable=SC1090
source "$RUNNER"

# --- event factory -----------------------------------------------------------
# action_event <id> <tool> <argskey> <argsval>
action_event() {
  jq -nc --arg id "$1" --arg tool "$2" --arg k "$3" --arg v "$4" \
    '{id:$id, source:"agent", kind:"ActionEvent", tool_name:$tool, action:{($k):$v}}'
}
# wrap a comma-separated list of event JSON objects into an {"items":[...]} blob
items() { printf '{"items":[%s]}' "$1"; }

echo "== §4.1 signature derivation =="

EV_FILE="$(action_event e1 str_replace_editor path /repo/lib/main.dart)"
[[ "$(oh_event_signature "$EV_FILE")" == "str_replace_editor|/repo/lib/main.dart" ]] \
  && ok "file tool → (tool, path)" \
  || bad "file tool sig wrong: '$(oh_event_signature "$EV_FILE")'"

EV_BASH="$(action_event e2 execute_bash command 'flutter build apk')"
[[ "$(oh_event_signature "$EV_BASH")" == "execute_bash|flutter build apk" ]] \
  && ok "shell tool → (tool, command)" \
  || bad "shell tool sig wrong: '$(oh_event_signature "$EV_BASH")'"

# command longer than 80 chars is truncated to its first 80
LONGCMD="$(printf 'x%.0s' {1..120})"
EV_LONG="$(action_event e3 execute_bash command "$LONGCMD")"
SIG_LONG="$(oh_event_signature "$EV_LONG")"
[[ "$SIG_LONG" == "execute_bash|$(printf '%s' "$LONGCMD" | cut -c1-80)" ]] \
  && ok "shell command truncated to first 80 chars" \
  || bad "shell truncation wrong (len $(printf '%s' "${SIG_LONG#execute_bash|}" | wc -c))"

# an action with no stable identifying arg is NOT counted (empty signature)
EV_NOARG="$(jq -nc '{id:"e4", source:"agent", kind:"ActionEvent", tool_name:"think", action:{thought:"hmm"}}')"
[[ -z "$(oh_event_signature "$EV_NOARG")" ]] \
  && ok "action with no stable arg → not counted (empty sig)" \
  || bad "no-arg action unexpectedly counted: '$(oh_event_signature "$EV_NOARG")'"

# non-agent / non-action events are ignored
EV_MSG="$(jq -nc '{id:"e5", source:"agent", kind:"MessageEvent", llm_message:{role:"assistant"}}')"
[[ -z "$(oh_event_signature "$EV_MSG")" ]] \
  && ok "MessageEvent ignored (empty sig)" \
  || bad "MessageEvent unexpectedly produced a sig"

echo "== declared at exactly the 3rd identical action =="
A1="$(action_event a1 execute_bash command 'flutter build apk')"
A2="$(action_event a2 execute_bash command 'flutter build apk')"
A3="$(action_event a3 execute_bash command 'flutter build apk')"

OH_SPIRAL_THRESHOLD=3
oh_spiral_reset
oh_spiral_feed "$(items "$A1")"; D1=$OH_SPIRAL_DECLARED
oh_spiral_feed "$(items "$A2")"; D2=$OH_SPIRAL_DECLARED
oh_spiral_feed "$(items "$A3")"; D3=$OH_SPIRAL_DECLARED
[[ "$D1" == "0" ]] && ok "1 identical → not declared" || bad "declared after 1 (D1=$D1)"
[[ "$D2" == "0" ]] && ok "2 identical → not declared" || bad "declared after 2 (D2=$D2)"
[[ "$D3" == "1" ]] && ok "3 identical → SPIRAL declared" || bad "NOT declared after 3 (D3=$D3)"

echo "== two-in-a-row in one batch → not declared =="
oh_spiral_reset
oh_spiral_feed "$(items "$A1,$A2")"
[[ "$OH_SPIRAL_DECLARED" == "0" ]] && ok "2-in-a-row (single batch) → not declared" \
  || bad "2-in-a-row wrongly declared"

echo "== distinct action interleaved → not declared =="
B="$(action_event b1 str_replace_editor path /repo/pubspec.yaml)"
# sequence A, A, B, A : longest identical run is 2 → no spiral
oh_spiral_reset
oh_spiral_feed "$(items "$A1,$A2,$B,$A3")"
[[ "$OH_SPIRAL_DECLARED" == "0" ]] && ok "A,A,B,A (distinct interleaved) → not declared" \
  || bad "distinct-interleaved wrongly declared"

echo "== rolling tracker spans poll batches =="
oh_spiral_reset
oh_spiral_feed "$(items "$A1")"
oh_spiral_feed "$(items "$A2")"
RES_PRE=$OH_SPIRAL_DECLARED
oh_spiral_feed "$(items "$A3")"
[[ "$RES_PRE" == "0" && "$OH_SPIRAL_DECLARED" == "1" ]] \
  && ok "spiral spans 3 separate poll batches" \
  || bad "cross-batch accumulation failed (pre=$RES_PRE final=$OH_SPIRAL_DECLARED)"

echo "== poll-overlap dedup: same event id never double-counts =="
oh_spiral_reset
# Re-feed a1 three times (same id) — the inclusive timestamp__gte re-fetch case.
oh_spiral_feed "$(items "$A1")"
oh_spiral_feed "$(items "$A1")"
oh_spiral_feed "$(items "$A1")"
[[ "$OH_SPIRAL_DECLARED" == "0" && "$OH_SPIRAL_COUNT" == "1" ]] \
  && ok "duplicate event id deduped (count stays 1, no spiral)" \
  || bad "duplicate id double-counted (count=$OH_SPIRAL_COUNT declared=$OH_SPIRAL_DECLARED)"

echo "== threshold is honored =="
A4="$(action_event a4 execute_bash command 'flutter build apk')"
OH_SPIRAL_THRESHOLD=4
oh_spiral_reset
oh_spiral_feed "$(items "$A1,$A2,$A3")"; T3=$OH_SPIRAL_DECLARED
oh_spiral_feed "$(items "$A4")";        T4=$OH_SPIRAL_DECLARED
[[ "$T3" == "0" ]] && ok "threshold 4: 3 repeats not yet declared" || bad "threshold 4 declared at 3 (T3=$T3)"
[[ "$T4" == "1" ]] && ok "threshold 4: declared at 4th repeat" || bad "threshold 4 not declared at 4 (T4=$T4)"

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
