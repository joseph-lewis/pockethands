#!/usr/bin/env bash
# test_context_overflow_classification.sh — PRD §4.2 / §4.4 (T5)
# ------------------------------------------------------------------------------
# Context-overflow ErrorEvent classification unit tests for
# ralph_runner_openhands.sh.
#
# Mechanism: source the runner as a library (RALPH_OH_RUNNER_LIB=1) so we can
# drive the PURE classifier functions directly — no loop body, no network:
#   - oh_extract_error_text — dump ErrorEvent items from an events blob
#   - oh_error_marker       — classify an ErrorEvent body → specific overflow
#                             marker vs generic RALPH_API_OFFLINE
# oh_poll_loop's ErrorEvent branch uses the SAME functions, so this exercises
# the real logic.
#
# Asserts (PRD §4.4):
#   1. An ErrorEvent carrying a "maximum context length" body → the specific
#      "RALPH_BLOCKED: context too long for model <model>" marker.
#   2. Each documented signature (context_length_exceeded, context window,
#      too many tokens, prompt is too long, reduce the length, HTTP 400+context)
#      classifies as the overflow marker — case-insensitively.
#   3. A generic ErrorEvent (e.g. a 503) stays RALPH_API_OFFLINE (regression).
#   4. The model string is interpolated into the overflow marker; an empty
#      model degrades to "the configured model" (never a bare "for model ").
#   5. oh_extract_error_text pulls ErrorEvent items and ignores non-ErrorEvents.
#   6. bash -n clean on the runner.
#
# Run: bash tests/scripts/test_context_overflow_classification.sh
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

type oh_extract_error_text >/dev/null 2>&1 && ok "oh_extract_error_text defined" || bad "oh_extract_error_text missing"
type oh_error_marker       >/dev/null 2>&1 && ok "oh_error_marker defined"       || bad "oh_error_marker missing"

MODEL="cp/claude-sonnet-4-7"
OVERFLOW_PREFIX="RALPH_BLOCKED: context too long for model $MODEL"
OFFLINE_MARKER="RALPH_API_OFFLINE: ErrorEvent in stream"

# helper: assert a classification result starts with / equals expected
starts_with() { case "$1" in "$2"*) return 0;; *) return 1;; esac; }

# --- oh_extract_error_text: pulls ErrorEvents, ignores other kinds -----------
EV_CTX='{"items":[
  {"source":"agent","kind":"MessageEvent","llm_message":{"role":"assistant","content":[{"type":"text","text":"working"}]}},
  {"source":"agent","kind":"ErrorEvent","error":"litellm.BadRequestError: This model maximum context length is 200000 tokens. However, your messages resulted in 250000 tokens."}
]}'
txt="$(oh_extract_error_text "$EV_CTX")"
[ -n "$txt" ] && printf '%s' "$txt" | grep -q 'maximum context length' \
  && ok "extract_error_text: pulls the ErrorEvent body" \
  || bad "extract_error_text: did not extract ErrorEvent body (got '$txt')"
printf '%s' "$txt" | grep -q 'MessageEvent' \
  && bad "extract_error_text: leaked a non-ErrorEvent" \
  || ok "extract_error_text: ignores non-ErrorEvent items"

EV_NO_ERR='{"items":[
  {"source":"agent","kind":"MessageEvent","llm_message":{"role":"assistant","content":[{"type":"text","text":"hi"}]}}
]}'
[ -z "$(oh_extract_error_text "$EV_NO_ERR")" ] \
  && ok "extract_error_text: empty when no ErrorEvent present" \
  || bad "extract_error_text: returned text with no ErrorEvent"

# --- (1) primary signature → overflow marker, model interpolated -------------
m="$(oh_error_marker "$txt" "$MODEL")"
starts_with "$m" "$OVERFLOW_PREFIX" \
  && ok "error_marker: 'maximum context length' → overflow marker w/ model" \
  || bad "error_marker: ctx body wrong → '$m'"
printf '%s' "$m" | grep -q 'exceeded its context window' \
  && ok "error_marker: overflow marker carries the human-readable tail" \
  || bad "error_marker: overflow marker missing explanatory tail → '$m'"

# --- (2) every documented signature classifies as overflow (case-insens.) ----
for sig in \
  "maximum context length" \
  "context_length_exceeded" \
  "context window" \
  "too many tokens" \
  "prompt is too long" \
  "reduce the length"
do
  body="some provider error: $sig here"
  m="$(oh_error_marker "$body" "$MODEL")"
  starts_with "$m" "$OVERFLOW_PREFIX" \
    && ok "error_marker: signature '$sig' → overflow" \
    || bad "error_marker: signature '$sig' misclassified → '$m'"
  # uppercased variant must also match (case-insensitive)
  upper="$(printf '%s' "$body" | tr '[:lower:]' '[:upper:]')"
  m="$(oh_error_marker "$upper" "$MODEL")"
  starts_with "$m" "$OVERFLOW_PREFIX" \
    && ok "error_marker: signature '$sig' (UPPERCASE) → overflow" \
    || bad "error_marker: signature '$sig' uppercase misclassified → '$m'"
done

# HTTP 400 + context (separate AND-rule, not a single substring)
m="$(oh_error_marker 'HTTP 400: the context for this request is invalid' "$MODEL")"
starts_with "$m" "$OVERFLOW_PREFIX" \
  && ok "error_marker: '400' + 'context' → overflow" \
  || bad "error_marker: 400+context misclassified → '$m'"

# --- (3) regression: generic ErrorEvent stays RALPH_API_OFFLINE --------------
EV_503='{"items":[
  {"source":"agent","kind":"ErrorEvent","error":"litellm.InternalServerError: 503 upstream connect error or disconnect"}
]}'
m="$(oh_error_marker "$(oh_extract_error_text "$EV_503")" "$MODEL")"
[ "$m" = "$OFFLINE_MARKER" ] \
  && ok "error_marker: generic 503 ErrorEvent → RALPH_API_OFFLINE (regression)" \
  || bad "error_marker: 503 misclassified → '$m'"

# A bare "400" with NO context word must NOT trip the overflow rule.
m="$(oh_error_marker 'HTTP 400: malformed request payload' "$MODEL")"
[ "$m" = "$OFFLINE_MARKER" ] \
  && ok "error_marker: '400' alone (no context) → RALPH_API_OFFLINE" \
  || bad "error_marker: bare 400 over-matched → '$m'"

# Empty body → offline (no ErrorEvent text means nothing to classify).
m="$(oh_error_marker '' "$MODEL")"
[ "$m" = "$OFFLINE_MARKER" ] \
  && ok "error_marker: empty body → RALPH_API_OFFLINE" \
  || bad "error_marker: empty body misclassified → '$m'"

# --- (4) empty model degrades gracefully -------------------------------------
m="$(oh_error_marker 'maximum context length exceeded' '')"
starts_with "$m" "RALPH_BLOCKED: context too long for model the configured model" \
  && ok "error_marker: empty model → 'the configured model'" \
  || bad "error_marker: empty model not handled → '$m'"
m="$(oh_error_marker 'maximum context length exceeded' 'null')"
starts_with "$m" "RALPH_BLOCKED: context too long for model the configured model" \
  && ok "error_marker: 'null' model → 'the configured model'" \
  || bad "error_marker: 'null' model not handled → '$m'"

# --- (5) end-to-end through the two real fixtures ----------------------------
m="$(oh_error_marker "$(oh_extract_error_text "$EV_CTX")" "$MODEL")"
starts_with "$m" "$OVERFLOW_PREFIX" \
  && ok "e2e: context-overflow ErrorEvent blob → overflow marker" \
  || bad "e2e: EV_CTX → '$m'"
m="$(oh_error_marker "$(oh_extract_error_text "$EV_503")" "$MODEL")"
[ "$m" = "$OFFLINE_MARKER" ] \
  && ok "e2e: generic ErrorEvent blob stays RALPH_API_OFFLINE" \
  || bad "e2e: EV_503 → '$m'"

# --- summary -----------------------------------------------------------------
echo "----------------------------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
echo "ALL GREEN: context-overflow ErrorEvent classification (T5)"
