#!/usr/bin/env bash
#
# test_oracle_context_completeness.sh — T5 oracle-prompt context completeness
# ------------------------------------------------------------------------------
# Verifies ralph_answer_question.sh composes the oracle prompt ($FULL_PROMPT)
# with ALL SIX context sections required by PRD §4.4 / tracker T5:
#   1. the PRD
#   2. the question
#   3. the tracker
#   4. the last ~30 journal entries (older entries are sliced off)
#   5. the guardrails
#   6. a <USER_PAST_DECISIONS> block (always present, even on cold start)
# and that the existing marker contract (the oracle.md template headers) is
# unchanged.
#
# It drives the REAL ralph_answer_question.sh in its compose-only test mode
# (RALPH_ANSWER_COMPOSE_ONLY=1) against a throwaway .ralph fixture — no network,
# no oracle-engine call, no MCPs. Plain `set -u` shell test mirroring
# test_ralph_oracle_profile_resolution.sh: any failed assertion increments FAIL;
# the script exits non-zero if FAIL > 0.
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

# ---- fixture builder ---------------------------------------------------------
# Scaffolds a throwaway project with a .ralph/ holding distinctive sentinels in
# every context file, plus 35 journal entries (so the ~30 slice drops the oldest
# 5). Echoes "<project_dir>|<question_file>".
build_fixture() {
  local dir; dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-oracle-ctx.XXXXXX")"
  mkdir -p "$dir/.ralph/questions/pending"

  printf '# PRD\n\nPRD_SENTINEL_MARKER: the spec body the oracle must see.\n' \
    > "$dir/.ralph/prd.md"

  printf '# Tracker\n\n- [x] T1 done\n- [ ] TRACKER_SENTINEL_MARKER current task\n' \
    > "$dir/.ralph/tracker.md"

  printf '# Guardrails\n\nGUARDRAILS_SENTINEL_MARKER: a hard-won lesson.\n' \
    > "$dir/.ralph/guardrails.md"

  # 35 journal entries. Entry 1 carries OLDEST_DROP_ME (should be sliced out by
  # the last-~30 window); entry 35 carries NEWEST_KEEP_ME (must survive).
  {
    printf '# Ralph Journal\n\n'
    local i tag
    for i in $(seq 1 35); do
      tag="JOURNAL_MID_$i"
      [ "$i" -eq 1 ]  && tag="OLDEST_DROP_ME"
      [ "$i" -eq 35 ] && tag="NEWEST_KEEP_ME"
      printf '### iter-%03d @ 2026-06-01 12:00\n- Note: %s\n\n' "$i" "$tag"
    done
  } > "$dir/.ralph/journal.md"

  # Minimal config (compose-only path reads it best-effort via jq; missing keys
  # are tolerated). No base_url/JWT so no network call is even attempted.
  printf '{ "runner": { "kind": "claude-tmux", "openhands": {} } }\n' \
    > "$dir/.ralph/config.json"

  local qf="$dir/.ralph/questions/pending/Q-20260601T000000Z.md"
  cat > "$qf" <<'EOF'
---
iter: 5
task: T5 — Oracle context completeness
asked_at: 2026-06-01T00:00:00Z
severity: minor
---
# Question
QUESTION_SENTINEL_MARKER: which option should the loop take?

## Options I considered
1. Option A — do the first thing.
2. Option B — do the second thing.

## My default guess (if forced)
Option A.
EOF

  printf '%s|%s' "$dir" "$qf"
}

# ============================================================================
echo "=== Composing the oracle prompt via RALPH_ANSWER_COMPOSE_ONLY=1 ==="
FIX="$(build_fixture)"
PROJ="${FIX%%|*}"
QF="${FIX##*|}"

PROMPT="$(RALPH_ANSWER_COMPOSE_ONLY=1 bash "$ANSWER" "$PROJ" "$QF" 2>/dev/null || true)"

if [ -z "$PROMPT" ]; then
  bad "compose-only produced no output"
  echo; echo "RESULT: $PASS passed, $FAIL failed"; exit 1
fi

# ---- the six required context sections --------------------------------------
echo "=== TEST: all six context sections present ==="
case "$PROMPT" in *"PRD_SENTINEL_MARKER"*)        ok "1. PRD section present" ;;        *) bad "1. PRD section MISSING" ;; esac
case "$PROMPT" in *"QUESTION_SENTINEL_MARKER"*)    ok "2. question section present" ;;   *) bad "2. question section MISSING" ;; esac
case "$PROMPT" in *"TRACKER_SENTINEL_MARKER"*)     ok "3. tracker section present" ;;    *) bad "3. tracker section MISSING" ;; esac
case "$PROMPT" in *"NEWEST_KEEP_ME"*)              ok "4. journal section present (recent entry kept)" ;; *) bad "4. journal section MISSING (recent entry not found)" ;; esac
case "$PROMPT" in *"GUARDRAILS_SENTINEL_MARKER"*)  ok "5. guardrails section present" ;; *) bad "5. guardrails section MISSING" ;; esac
case "$PROMPT" in *"<USER_PAST_DECISIONS>"*)       ok "6. <USER_PAST_DECISIONS> block present" ;; *) bad "6. <USER_PAST_DECISIONS> block MISSING" ;; esac

# ---- the ~30 window actually slices off the oldest entries ------------------
echo "=== TEST: last-~30 journal window drops the oldest entries ==="
case "$PROMPT" in
  *"OLDEST_DROP_ME"*) bad "oldest journal entry (#1 of 35) leaked into prompt — window not applied" ;;
  *)                  ok "oldest journal entry (#1 of 35) sliced off by the ~30 window" ;;
esac

# ---- marker contract unchanged (oracle.md template headers still present) ---
echo "=== TEST: marker contract unchanged (oracle.md template + section headers) ==="
case "$PROMPT" in *"Ralph Oracle"*)               ok "oracle.md template body present" ;; *) bad "oracle.md template body MISSING" ;; esac
case "$PROMPT" in *"## The PRD (for context)"*)    ok "'## The PRD (for context)' header intact" ;; *) bad "'## The PRD (for context)' header changed/MISSING" ;; esac
case "$PROMPT" in *"## The question to answer"*)   ok "'## The question to answer' header intact" ;; *) bad "'## The question to answer' header changed/MISSING" ;; esac

# ---- T14: stall-patterns section present AND before Decision principles -----
echo "=== TEST: '## Detecting stall patterns' present and before '## Decision principles' (T14) ==="
STALL_LINE="$(printf '%s\n' "$PROMPT" | grep -n '^## Detecting stall patterns' | head -1 | cut -d: -f1)"
DECISION_LINE="$(printf '%s\n' "$PROMPT" | grep -n '^## Decision principles' | head -1 | cut -d: -f1)"

if [ -n "$STALL_LINE" ]; then ok "'## Detecting stall patterns' section present"; else bad "'## Detecting stall patterns' section MISSING"; fi
if [ -n "$DECISION_LINE" ]; then ok "'## Decision principles' section present"; else bad "'## Decision principles' section MISSING"; fi
if [ -n "$STALL_LINE" ] && [ -n "$DECISION_LINE" ] && [ "$STALL_LINE" -lt "$DECISION_LINE" ]; then
  ok "stall-patterns section ($STALL_LINE) appears BEFORE Decision principles ($DECISION_LINE)"
else
  bad "stall-patterns section does NOT appear before Decision principles (stall=$STALL_LINE decision=$DECISION_LINE)"
fi

# Spot-check that the five stall-pattern fingerprints are actually present (not
# just an empty header). One distinctive phrase per pattern.
case "$PROMPT" in *'timed out after N s'*)        ok "pattern 1 (timed-out-after-N) present" ;; *) bad "pattern 1 (timed-out-after-N) MISSING" ;; esac
case "$PROMPT" in *'repeated 3+ times'*)          ok "pattern 2 (repeated-3+-times) present" ;; *) bad "pattern 2 (repeated-3+-times) MISSING" ;; esac
case "$PROMPT" in *'assembleDebug'*)              ok "pattern 3/4 (Gradle/assembleDebug) present" ;; *) bad "pattern 3/4 (Gradle/assembleDebug) MISSING" ;; esac
case "$PROMPT" in *'analysis paralysis'*)         ok "pattern 5 (analysis-paralysis) present" ;; *) bad "pattern 5 (analysis-paralysis) MISSING" ;; esac

# ---- compose-only must NOT write an answer file (no side effects) -----------
echo "=== TEST: compose-only mode has no side effects ==="
if [ -f "$PROJ/.ralph/questions/answered/$(basename "$QF")" ]; then
  bad "compose-only mode wrote an answer file (should be a no-op)"
else
  ok "compose-only mode wrote no answer file"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
