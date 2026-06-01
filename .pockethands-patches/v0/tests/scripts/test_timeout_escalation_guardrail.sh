#!/usr/bin/env bash
#
# test_timeout_escalation_guardrail.sh — T16 timeout-escalation guardrail tests
# ------------------------------------------------------------------------------
# Verifies the "## Timeout escalation rule" guardrail is present in BOTH:
#   (a) the guardrails template that ralph_init.sh writes for new loops:
#       .cursor/skills/ralph/templates/guardrails.md.tmpl
#   (b) the current running project guardrails: .ralph/guardrails.md
# and that ralph_init.sh still parses cleanly (`bash -n`).
#
# Acceptance (tracker T16):
#   - the guardrail text appears in ralph_init.sh's template block AND in the
#     current .ralph/guardrails.md
#   - `bash -n` passes (on ralph_init.sh)
#   - a grep-based test confirms the rule is present in both files
#
# Plain `set -e` shell test mirroring test_shell_timeout.sh: any failed
# assertion increments FAIL; the script exits non-zero if FAIL > 0.
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tests/scripts/ -> repo root is four levels up.
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
TMPL="$REPO_ROOT/.cursor/skills/ralph/templates/guardrails.md.tmpl"
CURRENT="$REPO_ROOT/.ralph/guardrails.md"
INIT="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_init.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

[ -f "$TMPL" ]    || { echo "FAIL: template not found: $TMPL" >&2; exit 1; }
[ -f "$CURRENT" ] || { echo "FAIL: current guardrails not found: $CURRENT" >&2; exit 1; }
[ -f "$INIT" ]    || { echo "FAIL: ralph_init.sh not found: $INIT" >&2; exit 1; }

# Distinctive lines that uniquely identify the timeout-escalation rule.
HEADING='## Timeout escalation rule'
LINE_FLOOR='Default shell timeout floor is RALPH_DEFAULT_SHELL_TIMEOUT_SEC'
LINE_RETRY='retry ONCE with timeout doubled'
LINE_THREE='3 identical failures in a row'

assert_in_file() {
  local label="$1" file="$2" needle="$3"
  if grep -qF "$needle" "$file"; then
    ok "$label: found \"$needle\""
  else
    bad "$label: MISSING \"$needle\""
  fi
}

echo "=== TEST 1: rule present in guardrails.md.tmpl template ==="
assert_in_file "tmpl" "$TMPL" "$HEADING"
assert_in_file "tmpl" "$TMPL" "$LINE_FLOOR"
assert_in_file "tmpl" "$TMPL" "$LINE_RETRY"
assert_in_file "tmpl" "$TMPL" "$LINE_THREE"

echo "=== TEST 2: rule present in current .ralph/guardrails.md ==="
assert_in_file "current" "$CURRENT" "$HEADING"
assert_in_file "current" "$CURRENT" "$LINE_FLOOR"
assert_in_file "current" "$CURRENT" "$LINE_RETRY"
assert_in_file "current" "$CURRENT" "$LINE_THREE"

echo "=== TEST 3: ralph_init.sh parses cleanly (bash -n) ==="
if bash -n "$INIT" 2>/tmp/ralph-openhandapp-iter015-init-bashn.err; then
  ok "bash -n clean on ralph_init.sh"
else
  bad "bash -n FAILED on ralph_init.sh: $(cat /tmp/ralph-openhandapp-iter015-init-bashn.err)"
fi
rm -f /tmp/ralph-openhandapp-iter015-init-bashn.err

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
