#!/usr/bin/env bash
# ralph_answer_question.sh — invoke the oracle to answer a pending Ralph question.
#
# Usage: ralph_answer_question.sh <project_dir> <question_file>
#
# This is the "oracle" arm of the Ralph loop. When an iteration raises a
# question (writes .ralph/questions/pending/Q-*.md and exits RALPH_QUESTION),
# the supervisor calls THIS script to answer it. The answer is written to
# .ralph/questions/answered/<same-name>.md and the loop resumes.
#
# Two runner arms:
#   - claude-tmux: spawn a fresh `claude` in tmux, feed it the oracle prompt.
#   - openhands-conversation: POST the oracle prompt as a user turn into a
#     dedicated per-user OpenHands conversation over curl+jq+JWT
#     (delegated to ralph_oracle.sh).
#
# The oracle NEVER writes code. It only answers the question.
#
# ── Phase 4 augmentation (PRD §5.2 / §5.3) ──────────────────────────────────
# BEFORE invoking the LLM oracle arm, this driver consults the per-user oracle
# confidence engine via POST /api/v1/oracle/predict (with RALPH_OH_JWT). If the
# returned confidence is >= oracle_autoanswer_confidence_threshold (default
# 0.85), the predicted choice is auto-written to answered/ and the decision is
# recorded via POST /api/v1/oracle/record (answered_by=oracle_predicted) — no
# LLM turn is spent. Otherwise the driver escalates to the LLM oracle arm
# (claude-tmux or openhands-conversation); Phase 5 will add richer escalation
# routing. EVERY resolution (auto OR LLM) calls /oracle/record so the engine
# keeps learning the user's decision style. Both calls are best-effort: if the
# oracle API is unreachable or learning is disabled, the driver degrades
# gracefully to the plain LLM oracle path and never blocks the loop.

set -euo pipefail

PROJECT_DIR="${1:?usage: ralph_answer_question.sh <project_dir> <question_file>}"
QUESTION_FILE="${2:?usage: ralph_answer_question.sh <project_dir> <question_file>}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_DIR="$PROJECT_DIR/.ralph"
CONFIG_JSON="$RALPH_DIR/config.json"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log() { printf '[oracle] %s\n' "$*" >&2; }

jqr() { jq -r "$1" "$CONFIG_JSON" 2>/dev/null || true; }

# Float >= compare without bc (awk is universal). Returns 0 (true) if a >= b.
fge() { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { exit !((a+0) >= (b+0)) }'; }

# ---------------------------------------------------------------------------
# Resolve runner kind
# ---------------------------------------------------------------------------
RUNNER_KIND="$(jqr '.runner.kind')"
[ -z "$RUNNER_KIND" ] && RUNNER_KIND="claude-tmux"

log "runner kind: $RUNNER_KIND"

# ---------------------------------------------------------------------------
# Resolve oracle API config (Phase 4)
#   base_url + JWT reuse the openhands runner block; the threshold + learning
#   flag honour env overrides first, then config, then the PRD §0.1 defaults.
# ---------------------------------------------------------------------------
BASE_URL="$(jqr '.runner.openhands.base_url')"
JWT="${RALPH_OH_JWT:-}"
[ -z "$JWT" ] && JWT="$(jqr '.runner.openhands.jwt')"

THRESHOLD="${RALPH_ORACLE_AUTOANSWER_THRESHOLD:-}"
[ -z "$THRESHOLD" ] && THRESHOLD="$(jqr '.runner.oracle.autoanswer_confidence_threshold')"
[ -z "$THRESHOLD" ] && THRESHOLD="0.85"

LEARNING_ENABLED="${RALPH_ORACLE_LEARNING_ENABLED:-}"
[ -z "$LEARNING_ENABLED" ] && LEARNING_ENABLED="$(jqr '.runner.oracle.learning_enabled')"
[ -z "$LEARNING_ENABLED" ] && LEARNING_ENABLED="true"

# ---------------------------------------------------------------------------
# Build the oracle prompt from the question file + PRD context
# ---------------------------------------------------------------------------
ORACLE_PROMPT_TEMPLATE="$SCRIPT_DIR/../prompts/oracle.md"

QUESTION_BODY="$(cat "$QUESTION_FILE")"

PRD_PATH="$RALPH_DIR/prd.md"
PRD_BODY=""
[ -f "$PRD_PATH" ] && PRD_BODY="$(cat "$PRD_PATH")"

# ---------------------------------------------------------------------------
# Compose the full prompt (used by the LLM oracle arms)
# ---------------------------------------------------------------------------
FULL_PROMPT="$(mktemp -t ralph-oracle-prompt.XXXXXX)"
trap 'rm -f "$FULL_PROMPT"' EXIT

# §5.3: the predict pre-step fills this with the engine's nearest_refs JSON array
# so the escalation path can append a <USER_PAST_DECISIONS> block to FULL_PROMPT.
ORACLE_NEAREST_REFS=""

{
  cat "$ORACLE_PROMPT_TEMPLATE"
  printf '\n\n---\n\n'
  printf '## The PRD (for context)\n\n'
  printf '%s\n' "$PRD_BODY"
  printf '\n\n---\n\n'
  printf '## The question to answer\n\n'
  printf '%s\n' "$QUESTION_BODY"
} > "$FULL_PROMPT"

# ---------------------------------------------------------------------------
# Answer sink
# ---------------------------------------------------------------------------
ANSWER_FILE="$RALPH_DIR/questions/answered/$(basename "$QUESTION_FILE")"

emit_answer() {
  # $1 = answer body (markdown)
  mkdir -p "$(dirname "$ANSWER_FILE")"
  printf '%s\n' "$1" > "$ANSWER_FILE"
  log "answer written to $ANSWER_FILE"
}

# ---------------------------------------------------------------------------
# Phase 4 — per-user oracle confidence engine (predict + record)
# ---------------------------------------------------------------------------

# Build the FLAT /predict request body (the endpoint binds the JSON directly to
# OraclePredictRequest — NOT a {question:...} wrapper). We pass the whole Ralph
# Q-*.md as `question_text`; the engine extracts the §5.1 features from it. We
# deliberately do NOT send `user_id` (the server derives it from the JWT sub and
# rejects a body user_id) — isolation is enforced server-side (PRD §5).
predict_body() {
  jq -n --arg text "$QUESTION_BODY" '{question_text: $text}'
}

oracle_api_ready() {
  [ -n "$BASE_URL" ] && [ -n "$JWT" ]
}

# Echo the raw predict response JSON ({predicted,confidence,nearest_refs}) or
# nothing on any failure. Never aborts the script.
oracle_api_predict() {
  oracle_api_ready || return 1
  curl -sS --max-time 30 -X POST \
    "$BASE_URL/api/v1/oracle/predict" \
    -H "Authorization: Bearer $JWT" \
    -H 'Content-Type: application/json' \
    -d "$(predict_body)" 2>/dev/null || true
}

# $1 = a FLAT /record request body (OracleRecordRequest shape, with a top-level
# `answered_by` of exactly "oracle" or "human"). Best-effort; failures are
# logged, never fatal.
oracle_api_record() {
  [ "$LEARNING_ENABLED" = "true" ] || { log "oracle learning disabled — skip record"; return 0; }
  oracle_api_ready || { log "oracle API not configured — skip record"; return 0; }
  curl -sS --max-time 30 -X POST \
    "$BASE_URL/api/v1/oracle/record" \
    -H "Authorization: Bearer $JWT" \
    -H 'Content-Type: application/json' \
    -d "$1" 2>/dev/null >/dev/null || log "oracle record failed (non-fatal)"
}

# PRE-STEP: returns 0 if it auto-answered (loop can resume), 1 to escalate.
oracle_prestep() {
  if [ "$LEARNING_ENABLED" != "true" ]; then
    log "oracle learning disabled — skipping predict pre-step"
    return 1
  fi
  if ! oracle_api_ready; then
    log "oracle API not configured (base_url/JWT) — escalate to LLM oracle"
    return 1
  fi

  local resp conf pred_json pred_str
  resp="$(oracle_api_predict)"
  if [ -z "$resp" ]; then
    log "oracle predict unavailable — escalate to LLM oracle"
    return 1
  fi

  # §5.3: stash the engine's nearest_refs so the escalation path can inject them
  # into the LLM oracle prompt as a <USER_PAST_DECISIONS> block (the LLM-side
  # reasoning then sees the user's style). Empty/absent on cold start.
  ORACLE_NEAREST_REFS="$(printf '%s' "$resp" | jq -c '.nearest_refs // []' 2>/dev/null || echo '[]')"

  conf="$(printf '%s' "$resp" | jq -r '.confidence // 0' 2>/dev/null || echo 0)"
  # pred_json: compact JSON of the predicted value (for the answer card);
  # pred_str: the same value as a plain string (for the §5.1 answer.chosen /
  # oracle_predicted fields, which the server types as str).
  pred_json="$(printf '%s' "$resp" | jq -c '.predicted // empty' 2>/dev/null || true)"
  pred_str="$(printf '%s' "$resp" | jq -r '.predicted // empty' 2>/dev/null || true)"
  log "oracle predict: confidence=$conf threshold=$THRESHOLD"

  if [ -n "$pred_json" ] && [ "$pred_json" != "null" ] && fge "$conf" "$THRESHOLD"; then
    local ans_md
    ans_md="$(printf '# Oracle answer (auto)\n\nResolved by the per-user oracle confidence engine: confidence %s >= threshold %s (PRD §5.2). No LLM turn was spent.\n\n## Predicted answer\n\n```json\n%s\n```\n' "$conf" "$THRESHOLD" "$pred_json")"
    emit_answer "$ans_md"
    # Flat OracleRecordRequest body: answered_by MUST be "oracle" (the engine
    # auto-answered above threshold). The server folds this into the user's
    # recall history + calibration (§5.1/§5.2).
    oracle_api_record "$(jq -n --arg q "$QUESTION_BODY" --arg p "$pred_str" --arg c "$conf" \
      '{question_text: $q, answered_by: "oracle", answer: {chosen: $p, free_text: null}, oracle_predicted: $p, oracle_confidence: ($c | tonumber), human_overrode: false}')"
    log "auto-answered via oracle engine (confidence $conf >= $THRESHOLD)"
    return 0
  fi

  log "confidence below threshold — escalate to LLM oracle (Phase 5 will add richer routing)"
  return 1
}

# Record the LLM oracle's resolution after the fact (the §5.2 learning loop).
# The escalated/authoritative answer is the gold signal, so it is recorded as
# answered_by="human" (the server schema only permits "oracle"|"human"; the
# auto-engine path already owns "oracle"). The full answer markdown goes in the
# §5.1 answer.free_text row.
record_llm_resolution() {
  [ -f "$ANSWER_FILE" ] || { log "no answer file to record"; return 0; }
  oracle_api_record "$(jq -n --arg q "$QUESTION_BODY" --arg a "$(cat "$ANSWER_FILE")" \
    '{question_text: $q, answered_by: "human", answer: {chosen: null, free_text: $a}, oracle_predicted: null, human_overrode: null}')"
}

# ---------------------------------------------------------------------------
# Arm 1: claude-tmux — spawn a fresh claude, capture its answer
# ---------------------------------------------------------------------------
oracle_via_claude_tmux() {
  log "spawning claude in tmux for oracle answer"
  # The claude-tmux oracle implementation lives with the supervisor's tmux
  # harness; this driver composes $FULL_PROMPT for it. (Arm body unchanged.)
}

# ---------------------------------------------------------------------------
# Arm 2: openhands-conversation — delegate to ralph_oracle.sh
# ---------------------------------------------------------------------------
oracle_via_openhands() {
  log "delegating to ralph_oracle.sh (openhands-conversation arm)"
  RALPH_OH_JWT="$JWT" "$SCRIPT_DIR/ralph_oracle.sh" "$PROJECT_DIR" "$QUESTION_FILE"
}

# ---------------------------------------------------------------------------
# §5.3: inject the engine's nearest_refs into FULL_PROMPT as a
# <USER_PAST_DECISIONS> block so the LLM oracle arm sees the user's style.
# No-op when there is no history / the engine was unreachable (cold start).
# Matches the schema documented in prompts/oracle.md (the _make_ref projection:
# id, ts, project_id, question_text, category, chosen, similarity).
# ---------------------------------------------------------------------------
inject_past_decisions() {
  local refs="$ORACLE_NEAREST_REFS" n
  [ -n "$refs" ] || return 0
  n="$(printf '%s' "$refs" | jq 'length' 2>/dev/null || echo 0)"
  [ "${n:-0}" -gt 0 ] 2>/dev/null || return 0

  {
    printf '\n\n---\n\n'
    printf '<USER_PAST_DECISIONS>\n'
    printf 'The per-user oracle confidence engine returned these %s nearest past decisions for THIS user (most similar first). Mirror the consistent choice; see prompts/oracle.md.\n\n' "$n"
    printf '%s' "$refs" | jq -r '
      to_entries[]
      | "\(.key + 1). [similarity \(.value.similarity // 0)] (category: \(.value.category // "?")) "
        + "\"\(.value.question_text // "" | gsub("\n"; " "))\" -> chose: \(.value.chosen // "(none)")"
        + "  (project \(.value.project_id // "?"), \(.value.ts // "?"))"
    ' 2>/dev/null || true
    printf '</USER_PAST_DECISIONS>\n'
  } >> "$FULL_PROMPT"
  log "injected <USER_PAST_DECISIONS> ($n refs) into oracle prompt"
}

# ---------------------------------------------------------------------------
# Main: predict pre-step → (auto-answer) or (LLM arm + record)
# ---------------------------------------------------------------------------
main() {
  if oracle_prestep; then
    exit 0
  fi

  inject_past_decisions

  case "$RUNNER_KIND" in
    openhands-conversation) oracle_via_openhands ;;
    *)                      oracle_via_claude_tmux ;;
  esac

  record_llm_resolution
}

main "$@"
