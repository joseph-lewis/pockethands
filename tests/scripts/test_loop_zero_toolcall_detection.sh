#!/usr/bin/env bash
# test_loop_zero_toolcall_detection.sh — PRD §4.1 / §4.4 (T4)
# ------------------------------------------------------------------------------
# Zero-tool-call wedge detector unit tests for ralph_runner_openhands.sh.
#
# Mechanism: source the runner as a library (RALPH_OH_RUNNER_LIB=1) so we can
# drive the PURE detector functions directly — no loop body, no network:
#   - oh_count_actions        — countable agent ActionEvents in an events blob
#   - oh_count_agent_messages — assistant MessageEvents (text replies) in a blob
#   - oh_idle_marker          — classify the idle-timeout cause from those counts
# oh_poll_loop uses the SAME functions, so this exercises the real logic.
#
# Asserts (PRD §4.4):
#   1. A MessageEvent + ZERO ActionEvent → the specific "not agentic-capable"
#      marker (NOT a bare "idle timeout").
#   2. ZERO of both → bare "RALPH_BLOCKED: idle timeout" (genuine hang/network).
#   3. Any ActionEvent (with or without a message) → bare "idle timeout" (the
#      model CAN tool-call; a slow/stuck working turn is not a capability wedge).
#   4. oh_count_actions counts agent ActionEvents and ignores non-agent /
#      non-ActionEvent noise; oh_count_agent_messages counts assistant
#      MessageEvents only.
#   5. bash -n clean on the runner.
#
# Run: bash tests/scripts/test_loop_zero_toolcall_detection.sh
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
RUNNER="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

command -v jq >/dev/null || { echo "jq required"; exit 2; }
[ -f "$RUNNER" ] || { echo "FATAL: runner not found: $RUNNER" >&2; exit 2; }

# --- bash -n gate ------------------------------------------------------------
if bash -n "$RUNNER"; then ok "bash -n clean on ralph_runner_openhands.sh"; else bad "bash -n failed on ralph_runner_openhands.sh"; fi

# --- source the runner as a library ------------------------------------------
# shellcheck source=/dev/null
RALPH_OH_RUNNER_LIB=1 source "$RUNNER"

type oh_count_actions        >/dev/null 2>&1 && ok "oh_count_actions defined"        || bad "oh_count_actions missing"
type oh_count_agent_messages >/dev/null 2>&1 && ok "oh_count_agent_messages defined" || bad "oh_count_agent_messages missing"
type oh_idle_marker          >/dev/null 2>&1 && ok "oh_idle_marker defined"          || bad "oh_idle_marker missing"

WEDGE_MARKER="RALPH_BLOCKED: model emitted a reply but no tool call (not agentic-capable?) — see capability probe"
IDLE_MARKER="RALPH_BLOCKED: idle timeout"

# --- Event-blob fixtures (current runner schema: source/kind/llm_message) -----

# One assistant MessageEvent (prose reply), no ActionEvent — the wedge signature.
EV_MSG_ONLY='{"items":[
  {"source":"agent","kind":"MessageEvent","timestamp":"2026-06-03T01:00:00.000000Z","llm_message":{"role":"assistant","content":[{"type":"text","text":"I will edit the file now."}]}}
]}'

# A working turn: one agent ActionEvent (edit) plus a chatty MessageEvent.
EV_ACTION_AND_MSG='{"items":[
  {"source":"agent","kind":"MessageEvent","timestamp":"2026-06-03T01:00:00.000000Z","llm_message":{"role":"assistant","content":[{"type":"text","text":"Editing."}]}},
  {"source":"agent","kind":"ActionEvent","timestamp":"2026-06-03T01:00:01.000000Z","tool_name":"str_replace_editor","action":{"path":"/work/foo.py"}}
]}'

# Two agent ActionEvents (bash + editor), no message.
EV_ACTIONS_ONLY='{"items":[
  {"source":"agent","kind":"ActionEvent","timestamp":"2026-06-03T01:00:00.000000Z","tool_name":"bash","action":{"command":"ls -la /work"}},
  {"source":"agent","kind":"ActionEvent","timestamp":"2026-06-03T01:00:01.000000Z","tool_name":"file_editor","action":{"path":"/work/bar.py"}}
]}'

# Pure noise: a user MessageEvent + an Observation — neither should be counted.
EV_NOISE='{"items":[
  {"source":"user","kind":"MessageEvent","timestamp":"2026-06-03T01:00:00.000000Z","llm_message":{"role":"user","content":[{"type":"text","text":"hi"}]}},
  {"source":"agent","kind":"ObservationEvent","timestamp":"2026-06-03T01:00:01.000000Z"}
]}'

# Empty stream.
EV_EMPTY='{"items":[]}'

# --- counting helpers --------------------------------------------------------
[ "$(oh_count_agent_messages "$EV_MSG_ONLY")" = "1" ]      && ok "count_messages: 1 assistant MessageEvent"      || bad "count_messages: MSG_ONLY != 1 (got $(oh_count_agent_messages "$EV_MSG_ONLY"))"
[ "$(oh_count_actions "$EV_MSG_ONLY")" = "0" ]             && ok "count_actions: 0 for a message-only blob"      || bad "count_actions: MSG_ONLY != 0 (got $(oh_count_actions "$EV_MSG_ONLY"))"
[ "$(oh_count_actions "$EV_ACTIONS_ONLY")" = "2" ]         && ok "count_actions: 2 agent ActionEvents"           || bad "count_actions: ACTIONS_ONLY != 2 (got $(oh_count_actions "$EV_ACTIONS_ONLY"))"
[ "$(oh_count_agent_messages "$EV_ACTIONS_ONLY")" = "0" ]  && ok "count_messages: 0 for an action-only blob"     || bad "count_messages: ACTIONS_ONLY != 0 (got $(oh_count_agent_messages "$EV_ACTIONS_ONLY"))"
[ "$(oh_count_actions "$EV_NOISE")" = "0" ]                && ok "count_actions: ignores non-agent / non-Action" || bad "count_actions: NOISE != 0 (got $(oh_count_actions "$EV_NOISE"))"
[ "$(oh_count_agent_messages "$EV_NOISE")" = "0" ]         && ok "count_messages: ignores user MessageEvent"     || bad "count_messages: NOISE != 0 (got $(oh_count_agent_messages "$EV_NOISE"))"
[ "$(oh_count_actions "$EV_EMPTY")" = "0" ]                && ok "count_actions: 0 for empty stream"             || bad "count_actions: EMPTY != 0 (got $(oh_count_actions "$EV_EMPTY"))"

# --- classifier: oh_idle_marker (the §4.1 decision) --------------------------
# (1) message >=1, actions = 0  → wedge marker
[ "$(oh_idle_marker 0 1)" = "$WEDGE_MARKER" ] && ok "idle_marker: msg+no-action → not-agentic-capable marker" || bad "idle_marker: (0,1) wrong → '$(oh_idle_marker 0 1)'"
# (2) 0 + 0 → bare idle timeout
[ "$(oh_idle_marker 0 0)" = "$IDLE_MARKER" ]  && ok "idle_marker: no-output hang → bare idle timeout"        || bad "idle_marker: (0,0) wrong → '$(oh_idle_marker 0 0)'"
# (3) actions present → bare idle timeout (capable model, just slow/stuck)
[ "$(oh_idle_marker 2 0)" = "$IDLE_MARKER" ]  && ok "idle_marker: actions-only → bare idle timeout"           || bad "idle_marker: (2,0) wrong → '$(oh_idle_marker 2 0)'"
[ "$(oh_idle_marker 1 1)" = "$IDLE_MARKER" ]  && ok "idle_marker: action+message → bare idle timeout"         || bad "idle_marker: (1,1) wrong → '$(oh_idle_marker 1 1)'"
# Defensive: non-numeric args degrade to 0 → bare idle timeout (never crash).
[ "$(oh_idle_marker '' '')" = "$IDLE_MARKER" ] && ok "idle_marker: empty args → bare idle timeout"            || bad "idle_marker: ('','') wrong → '$(oh_idle_marker '' '')'"

# --- end-to-end of the two real fixtures through count → classify ------------
m="$(oh_idle_marker "$(oh_count_actions "$EV_MSG_ONLY")" "$(oh_count_agent_messages "$EV_MSG_ONLY")")"
[ "$m" = "$WEDGE_MARKER" ] && ok "e2e: prose-only blob classifies as wedge"  || bad "e2e: MSG_ONLY → '$m'"
m="$(oh_idle_marker "$(oh_count_actions "$EV_ACTION_AND_MSG")" "$(oh_count_agent_messages "$EV_ACTION_AND_MSG")")"
[ "$m" = "$IDLE_MARKER" ]  && ok "e2e: action+message blob stays idle timeout" || bad "e2e: ACTION_AND_MSG → '$m'"

# --- summary -----------------------------------------------------------------
echo "----------------------------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
echo "ALL GREEN: zero-tool-call wedge detector (T4)"
