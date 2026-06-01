#!/usr/bin/env bash
#
# test_session_healing.sh — T17 session self-healing integration test
# ------------------------------------------------------------------------------
# Exercises the FULL session-self-healing chain end-to-end through the REAL
# ralph_answer_question.sh, with no network / no oracle-engine call / no MCPs:
#
#   (a) a mock iter exits with a timeout error — modelled as a fixture whose
#       journal records a "timed out after N s" iter failure (the scenario that
#       triggers an oracle escalation);
#   (b) the composed oracle prompt contains the T14 stall-pattern fingerprints
#       (so the oracle SEES how to diagnose the timeout) and they appear BEFORE
#       the "## Decision principles" section (priority ordering preserved);
#   (c) the oracle's "timed out → retry with doubled timeout" answer is parsed
#       and written to .ralph/questions/answered/<same-name>.md;
#   (d) the lesson sentinel (T15) embedded in the oracle's stdout is parsed and
#       atomically appended to .ralph/guardrails.md, with the answer file
#       carrying `oracle_lesson_appended: true`.
#
# This is the integration sibling of the per-task unit tests:
#   - T14 fingerprints      -> test_oracle_context_completeness.sh
#   - T15 lesson append     -> test_oracle_guardrail_lesson.sh
# Here we drive BOTH seams against ONE timeout-scenario fixture to prove the
# whole T12->T16 chain holds together. It uses the same two public test seams:
#   - RALPH_ANSWER_COMPOSE_ONLY=1   (prompt-fingerprint assertion, parts a-b)
#   - RALPH_ANSWER_LESSON_FROM=<f>  (parse + append + answered/ write, parts c-d)
# Plain `set -u` shell test mirroring test_oracle_guardrail_lesson.sh: any failed
# assertion increments FAIL; the script exits non-zero if FAIL > 0.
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

# ---- timeout-scenario fixture builder ---------------------------------------
# Scaffolds a throwaway project whose journal records a "timed out after N s"
# iter failure (the mock iter from part a), plus the usual PRD/tracker/guardrails
# context. guardrails.md starts with one distinctive seed line so appends are
# detectable precisely. Echoes "<project_dir>|<question_file>".
build_fixture() {
  local dir; dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-session-heal.XXXXXX")"
  mkdir -p "$dir/.ralph/questions/pending" "$dir/.ralph/questions/answered"

  printf '# PRD\n\nPRD body for the session-healing integration test.\n' \
    > "$dir/.ralph/prd.md"
  printf '# Tracker\n\n- [x] T1 done\n- [ ] T-current — build the widget under test.\n' \
    > "$dir/.ralph/tracker.md"
  printf '# Guardrails\n\nGUARDRAILS_SEED_LINE: existing lesson.\n' \
    > "$dir/.ralph/guardrails.md"

  # (a) The mock iter that exited with a timeout error, recorded in the journal.
  cat > "$dir/.ralph/journal.md" <<'EOF'
# Ralph Journal

### iter-041 @ 2026-06-01 12:00
- Ran `flutter test test/foo_test.dart`.
- Result: failed — ERROR: command timed out after 30 s during assembleDebug.

### iter-042 @ 2026-06-01 12:05
- Retried `flutter test test/foo_test.dart` — timed out after 30 s again.
- Raised a question rather than retry a third time.
EOF

  printf '{ "runner": { "kind": "claude-tmux", "openhands": {} } }\n' \
    > "$dir/.ralph/config.json"

  local qf="$dir/.ralph/questions/pending/Q-20260601T120500Z.md"
  cat > "$qf" <<'EOF'
---
iter: 42
task: T-current — build the widget under test.
asked_at: 2026-06-01T12:05:00Z
severity: blocking
---
# Question
`flutter test test/foo_test.dart` has timed out after 30 s twice in a row during
assembleDebug. Should I keep retrying, change approach, or extend the timeout?

## Context
.ralph/journal.md iter-041 + iter-042 both show "timed out after 30 s".

## Options I considered
1. Retry with a longer timeout (the build was mid-compile, not broken).
2. Switch to a different test approach entirely.

## My default guess (if forced)
Option 1 — extend the timeout; a Gradle build mid-compile is normal silence.
EOF

  printf '%s|%s' "$dir" "$qf"
}

# ============================================================================
# Parts (a)+(b): the oracle prompt carries the T14 stall-pattern fingerprints,
# before the Decision principles section, for the timeout-scenario question.
# ============================================================================
echo "=== TEST (a/b): oracle prompt carries the T14 stall fingerprints (timeout scenario) ==="
FIXA="$(build_fixture)"; PROJA="${FIXA%%|*}"; QFA="${FIXA##*|}"
PROMPT="$(RALPH_ANSWER_COMPOSE_ONLY=1 bash "$ANSWER" "$PROJA" "$QFA" 2>/dev/null || true)"

if [ -z "$PROMPT" ]; then
  bad "compose-only produced no output"
  echo; echo "RESULT: $PASS passed, $FAIL failed"; exit 1
fi

# The five T14 fingerprints (one distinctive phrase each).
case "$PROMPT" in *'timed out after N s'*) ok "fingerprint 1 (timed-out-after-N) present" ;; *) bad "fingerprint 1 (timed-out-after-N) MISSING" ;; esac
case "$PROMPT" in *'repeated 3+ times'*)   ok "fingerprint 2 (repeated-3+-times) present" ;; *) bad "fingerprint 2 (repeated-3+-times) MISSING" ;; esac
case "$PROMPT" in *'assembleDebug'*)       ok "fingerprint 3/4 (Gradle/assembleDebug) present" ;; *) bad "fingerprint 3/4 (Gradle/assembleDebug) MISSING" ;; esac
case "$PROMPT" in *'analysis paralysis'*)  ok "fingerprint 5 (analysis-paralysis) present" ;; *) bad "fingerprint 5 (analysis-paralysis) MISSING" ;; esac

# The stall section must precede the general Decision principles (priority).
STALL_LINE="$(printf '%s\n' "$PROMPT" | grep -n '^## Detecting stall patterns' | head -1 | cut -d: -f1)"
DECISION_LINE="$(printf '%s\n' "$PROMPT" | grep -n '^## Decision principles' | head -1 | cut -d: -f1)"
if [ -n "$STALL_LINE" ] && [ -n "$DECISION_LINE" ] && [ "$STALL_LINE" -lt "$DECISION_LINE" ]; then
  ok "stall-patterns section ($STALL_LINE) appears BEFORE Decision principles ($DECISION_LINE)"
else
  bad "stall-patterns section not before Decision principles (stall=$STALL_LINE decision=$DECISION_LINE)"
fi

# The scenario's journal timeout context made it into the prompt (proves the
# oracle sees the failing iter, part a).
case "$PROMPT" in *'timed out after 30 s again'*) ok "scenario journal timeout context reached the oracle prompt" ;; *) bad "scenario journal timeout context MISSING from oracle prompt" ;; esac

# ============================================================================
# Parts (c)+(d): the oracle's timeout-retry answer + lesson sentinel are parsed,
# the answer is written to answered/, and the lesson appended to guardrails.md.
# ============================================================================
echo "=== TEST (c/d): oracle answer written to answered/ + lesson appended to guardrails.md ==="
FIXB="$(build_fixture)"; PROJB="${FIXB%%|*}"; QFB="${FIXB##*|}"
GUARDB="$PROJB/.ralph/guardrails.md"
ANSB="$PROJB/.ralph/questions/answered/$(basename "$QFB")"

# Mock oracle stdout: the "timed out -> retry with doubled timeout" verdict, plus
# a T15 guardrail-lesson sentinel block. Trailing prose must NOT leak.
STDOUT_B="$(mktemp "${TMPDIR:-/tmp}/ralph-heal-stdout.XXXXXX")"
cat > "$STDOUT_B" <<'EOF'
# Oracle answer

Option 1 — retry with timeout_sec doubled (60 s). The build was mid-compile
during assembleDebug; silence is normal. The command is NOT broken.

RALPH_ORACLE_GUARDRAIL_LESSON:
## Lesson 2026-06-01 (oracle)
- iters 41-42 hit "timed out after 30 s" on `flutter test` during assembleDebug.
- Rule: on a build/compile timeout, double timeout_sec ONCE (30->60->900) before
  changing approach; Gradle silence during compile is normal, the cmd is fine.

TRAILING_PROSE_SHOULD_NOT_LEAK: this paragraph follows the lesson block.
EOF

GUARD_BEFORE="$(wc -l < "$GUARDB")"
RALPH_ANSWER_LESSON_FROM="$STDOUT_B" bash "$ANSWER" "$PROJB" "$QFB" >/dev/null 2>&1 || true
GUARD_AFTER="$(wc -l < "$GUARDB")"

# (c) the answer landed in answered/ and carries the oracle's retry verdict.
if [ -f "$ANSB" ]; then
  ok "oracle answer written to answered/$(basename "$QFB")"
else
  bad "oracle answer NOT written to answered/$(basename "$QFB")"
fi
if [ -f "$ANSB" ] && grep -q 'retry with timeout_sec doubled' "$ANSB"; then
  ok "answer carries the timeout-retry verdict"
else
  bad "answer does NOT carry the timeout-retry verdict"
fi

# (d) the lesson sentinel was parsed + appended; frontmatter flag set true.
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
if grep -q 'TRAILING_PROSE_SHOULD_NOT_LEAK' "$GUARDB"; then
  bad "trailing answer prose leaked into guardrails.md (capture not bounded)"
else
  ok "trailing answer prose did NOT leak into guardrails.md"
fi
if grep -q 'GUARDRAILS_SEED_LINE: existing lesson.' "$GUARDB"; then
  ok "existing guardrails content preserved (append, not overwrite)"
else
  bad "existing guardrails content was clobbered"
fi
if [ -f "$ANSB" ] && grep -q '^oracle_lesson_appended: true' "$ANSB"; then
  ok "answer file carries oracle_lesson_appended: true"
else
  bad "answer file missing oracle_lesson_appended: true"
fi

# ---- cleanup scratch stdout file --------------------------------------------
rm -f "$STDOUT_B" 2>/dev/null || true

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
