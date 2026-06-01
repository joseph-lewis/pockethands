#!/usr/bin/env bash
#
# test_oracle_guardrail_lesson.sh — T15 oracle-written guardrail lessons
# ------------------------------------------------------------------------------
# Verifies the T15 chain in ralph_answer_question.sh:
#   (a) the composed oracle prompt instructs the oracle to emit the sentinel
#       `RALPH_ORACLE_GUARDRAIL_LESSON:` when it diagnoses a systematic mistake;
#   (b) when a mock oracle stdout CONTAINS that sentinel, the lesson block is
#       parsed out and atomically APPENDED to .ralph/guardrails.md, and the
#       answer file carries `oracle_lesson_appended: true`;
#   (c) when a mock oracle stdout does NOT contain the sentinel, guardrails.md is
#       left UNCHANGED and the answer file carries `oracle_lesson_appended: false`;
#   (d) trailing answer prose after the lesson block does NOT leak into
#       guardrails.md (the capture is bounded by the first blank line).
#
# It drives the REAL ralph_answer_question.sh via two test seams:
#   - RALPH_ANSWER_COMPOSE_ONLY=1   (prompt-instruction assertion, part a)
#   - RALPH_ANSWER_LESSON_FROM=<f>  (parse + append + frontmatter, parts b-d)
# against throwaway .ralph fixtures — no network, no oracle-engine call, no MCPs.
# Plain `set -u` shell test mirroring test_oracle_context_completeness.sh: any
# failed assertion increments FAIL; the script exits non-zero if FAIL > 0.
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tests/scripts/ -> repo root is four levels up:
#   .pockethands-patches/v0/tests/scripts/  ->  repo root
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
ANSWER="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_answer_question.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

command -v jq   >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
command -v awk  >/dev/null 2>&1 || { echo "SKIP: awk not installed"; exit 0; }
[ -f "$ANSWER" ] || { echo "FAIL: ralph_answer_question.sh under test not found: $ANSWER" >&2; exit 1; }

# ---- minimal .ralph fixture builder -----------------------------------------
# Echoes "<project_dir>|<question_file>". guardrails.md starts with a single
# distinctive seed line so we can detect appends precisely.
build_fixture() {
  local dir; dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-oracle-lesson.XXXXXX")"
  mkdir -p "$dir/.ralph/questions/pending" "$dir/.ralph/questions/answered"

  printf '# PRD\n\nPRD body.\n'                              > "$dir/.ralph/prd.md"
  printf '# Tracker\n\n- [ ] T current.\n'                   > "$dir/.ralph/tracker.md"
  printf '# Guardrails\n\nGUARDRAILS_SEED_LINE: existing.\n' > "$dir/.ralph/guardrails.md"
  printf '# Ralph Journal\n\n### iter-001\n- note\n'         > "$dir/.ralph/journal.md"
  printf '{ "runner": { "kind": "claude-tmux", "openhands": {} } }\n' \
    > "$dir/.ralph/config.json"

  local qf="$dir/.ralph/questions/pending/Q-20260601T000000Z.md"
  cat > "$qf" <<'EOF'
---
iter: 15
task: T15 — oracle guardrail lessons
asked_at: 2026-06-01T00:00:00Z
severity: minor
---
# Question
Which option should the loop take?

## Options I considered
1. Option A.
2. Option B.

## My default guess (if forced)
Option A.
EOF
  printf '%s|%s' "$dir" "$qf"
}

# ============================================================================
# Part (a): the composed oracle prompt carries the sentinel instruction.
# ============================================================================
echo "=== TEST (a): oracle prompt instructs emitting RALPH_ORACLE_GUARDRAIL_LESSON ==="
FIXA="$(build_fixture)"; PROJA="${FIXA%%|*}"; QFA="${FIXA##*|}"
PROMPT="$(RALPH_ANSWER_COMPOSE_ONLY=1 bash "$ANSWER" "$PROJA" "$QFA" 2>/dev/null || true)"

case "$PROMPT" in
  *"RALPH_ORACLE_GUARDRAIL_LESSON:"*) ok "prompt mentions the RALPH_ORACLE_GUARDRAIL_LESSON sentinel" ;;
  *)                                  bad "prompt does NOT mention the sentinel" ;;
esac
case "$PROMPT" in
  *"## Lesson <ISO-date> (oracle)"*)  ok "prompt documents the '## Lesson <ISO-date> (oracle)' block format" ;;
  *)                                  bad "prompt does NOT document the lesson block format" ;;
esac
# The instruction must precede the general decision principles (part of the
# higher-priority stall-patterns block spliced in by T14).
STALL_INSTR_LINE="$(printf '%s\n' "$PROMPT" | grep -n 'RALPH_ORACLE_GUARDRAIL_LESSON:' | head -1 | cut -d: -f1)"
DECISION_LINE="$(printf '%s\n' "$PROMPT" | grep -n '^## Decision principles' | head -1 | cut -d: -f1)"
if [ -n "$STALL_INSTR_LINE" ] && [ -n "$DECISION_LINE" ] && [ "$STALL_INSTR_LINE" -lt "$DECISION_LINE" ]; then
  ok "sentinel instruction ($STALL_INSTR_LINE) appears BEFORE Decision principles ($DECISION_LINE)"
else
  bad "sentinel instruction not before Decision principles (instr=$STALL_INSTR_LINE decision=$DECISION_LINE)"
fi

# ============================================================================
# Part (b): a sentinel-bearing oracle stdout appends the lesson + sets the flag.
# ============================================================================
echo "=== TEST (b): sentinel present -> lesson appended to guardrails.md ==="
FIXB="$(build_fixture)"; PROJB="${FIXB%%|*}"; QFB="${FIXB##*|}"
GUARDB="$PROJB/.ralph/guardrails.md"
ANSB="$PROJB/.ralph/questions/answered/$(basename "$QFB")"

STDOUT_B="$(mktemp "${TMPDIR:-/tmp}/ralph-lesson-stdout.XXXXXX")"
cat > "$STDOUT_B" <<'EOF'
# Oracle answer

Choose Option A — it is reversible and matches the prior decisions.

RALPH_ORACLE_GUARDRAIL_LESSON:
## Lesson 2026-06-01 (oracle)
- The worker repeated `flutter test` 4 times after timeouts instead of raising a question.
- Rule: on a "timed out after N s" error, double timeout_sec ONCE, then raise RALPH_QUESTION.

TRAILING_PROSE_SHOULD_NOT_LEAK: this paragraph follows the lesson block.
EOF

GUARD_BEFORE="$(wc -l < "$GUARDB")"
RALPH_ANSWER_LESSON_FROM="$STDOUT_B" bash "$ANSWER" "$PROJB" "$QFB" >/dev/null 2>&1 || true
GUARD_AFTER="$(wc -l < "$GUARDB")"

if [ "$GUARD_AFTER" -gt "$GUARD_BEFORE" ]; then
  ok "guardrails.md grew ($GUARD_BEFORE -> $GUARD_AFTER lines)"
else
  bad "guardrails.md did NOT grow ($GUARD_BEFORE -> $GUARD_AFTER lines)"
fi
if grep -q '## Lesson 2026-06-01 (oracle)' "$GUARDB"; then
  ok "lesson header appended to guardrails.md"
else
  bad "lesson header NOT found in guardrails.md"
fi
if grep -q 'double timeout_sec ONCE' "$GUARDB"; then
  ok "lesson body appended to guardrails.md"
else
  bad "lesson body NOT found in guardrails.md"
fi
# Part (d): bounded capture — trailing prose must NOT leak.
if grep -q 'TRAILING_PROSE_SHOULD_NOT_LEAK' "$GUARDB"; then
  bad "trailing answer prose leaked into guardrails.md (capture not bounded)"
else
  ok "trailing answer prose did NOT leak into guardrails.md"
fi
# The original seed line must survive (append, not overwrite).
if grep -q 'GUARDRAILS_SEED_LINE: existing.' "$GUARDB"; then
  ok "existing guardrails content preserved (append, not overwrite)"
else
  bad "existing guardrails content was clobbered"
fi
# Answer-file frontmatter flag.
if [ -f "$ANSB" ] && grep -q '^oracle_lesson_appended: true' "$ANSB"; then
  ok "answer file carries oracle_lesson_appended: true"
else
  bad "answer file missing oracle_lesson_appended: true"
fi

# ============================================================================
# Part (c): a sentinel-FREE oracle stdout leaves guardrails.md unchanged.
# ============================================================================
echo "=== TEST (c): sentinel absent -> guardrails.md unchanged, flag false ==="
FIXC="$(build_fixture)"; PROJC="${FIXC%%|*}"; QFC="${FIXC##*|}"
GUARDC="$PROJC/.ralph/guardrails.md"
ANSC="$PROJC/.ralph/questions/answered/$(basename "$QFC")"

STDOUT_C="$(mktemp "${TMPDIR:-/tmp}/ralph-lesson-stdout.XXXXXX")"
cat > "$STDOUT_C" <<'EOF'
# Oracle answer

Choose Option B. No systematic mistake here — a routine ambiguity, so no lesson.
EOF

GUARDC_SHA_BEFORE="$(shasum "$GUARDC" | awk '{print $1}')"
RALPH_ANSWER_LESSON_FROM="$STDOUT_C" bash "$ANSWER" "$PROJC" "$QFC" >/dev/null 2>&1 || true
GUARDC_SHA_AFTER="$(shasum "$GUARDC" | awk '{print $1}')"

if [ "$GUARDC_SHA_BEFORE" = "$GUARDC_SHA_AFTER" ]; then
  ok "guardrails.md unchanged when no sentinel present"
else
  bad "guardrails.md was modified despite no sentinel"
fi
if [ -f "$ANSC" ] && grep -q '^oracle_lesson_appended: false' "$ANSC"; then
  ok "answer file carries oracle_lesson_appended: false"
else
  bad "answer file missing oracle_lesson_appended: false"
fi

# ---- cleanup scratch stdout files -------------------------------------------
rm -f "$STDOUT_B" "$STDOUT_C" 2>/dev/null || true

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
