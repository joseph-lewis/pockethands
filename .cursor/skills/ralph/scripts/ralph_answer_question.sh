#!/usr/bin/env bash
# ralph_answer_question.sh — spawn a fresh-context "oracle" cursor-agent to answer
# the most recent pending question and unblock the loop.
#
# Called by _loop_inner.sh when an iteration exits RALPH_QUESTION.
# Can also be called manually:
#   ralph_answer_question.sh [--project-root <path>] [--question <file>] [--oracle-model <m>]
#
# - If --question is omitted, picks the oldest file in .ralph/questions/pending/.
# - The oracle runs with a DIFFERENT model from the loop iter when possible (set
#   oracle_model in config.json under loop, or pass --oracle-model). Fresh context
#   + different model = best chance of catching mistakes.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
QUESTION_FILE=""
ORACLE_MODEL=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --question) QUESTION_FILE="$2"; shift 2 ;;
    --oracle-model) ORACLE_MODEL="$2"; shift 2 ;;
    -h|--help) sed -n '2,15p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die "Unknown flag: $1" ;;
  esac
done

PROJECT_ROOT="$(resolve_project_root "$PROJECT_ROOT")"
require_ralph_initialized "$PROJECT_ROOT"
cd "$PROJECT_ROOT"

CONFIG=".ralph/config.json"
QUESTIONS_DIR=".ralph/questions"
PENDING_DIR="$QUESTIONS_DIR/pending"
ANSWERED_DIR="$QUESTIONS_DIR/answered"
RESOLVED_DIR="$QUESTIONS_DIR/resolved"

mkdir -p "$PENDING_DIR" "$ANSWERED_DIR" "$RESOLVED_DIR"

# Pick the oldest pending question if not given.
if [[ -z "$QUESTION_FILE" ]]; then
  QUESTION_FILE="$(ls -1t "$PENDING_DIR"/Q-*.md 2>/dev/null | tail -1 || true)"
  if [[ -z "$QUESTION_FILE" ]]; then
    say "No pending questions in $PENDING_DIR — nothing to answer."
    exit 0
  fi
fi
[[ -f "$QUESTION_FILE" ]] || die "Question file not found: $QUESTION_FILE"
QUESTION_ABS="$(cd "$(dirname "$QUESTION_FILE")" && pwd)/$(basename "$QUESTION_FILE")"

# Determine oracle model.
if [[ -z "$ORACLE_MODEL" ]]; then
  # Try config.json: loop.oracle_model. Fall back to loop.default_model. Fall back to "auto".
  ORACLE_MODEL="$(json_get "$CONFIG" loop.oracle_model)"
  [[ -z "$ORACLE_MODEL" || "$ORACLE_MODEL" == "null" ]] && ORACLE_MODEL="auto"
fi

# Decide which runner the oracle should use. The oracle MUST mirror the main
# runner's auth model — otherwise we end up trying to hit an API we have no
# key for (the original bug). Rules:
#   - runner.kind == "python"      → oracle uses ralph_runner.py + API key (legacy)
#   - runner.kind == "claude-tmux" → oracle uses ralph_runner_claude.sh (subscription, full MCP)
RUNNER_KIND="$(json_get "$CONFIG" runner.kind)"
[[ -z "$RUNNER_KIND" || "$RUNNER_KIND" == "null" ]] && RUNNER_KIND="python"

RUNNER_PY="$SCRIPT_DIR/ralph_runner.py"
RUNNER_CLAUDE="$SCRIPT_DIR/ralph_runner_claude.sh"
RUNNER_OH="$SCRIPT_DIR/ralph_runner_openhands.sh"

if [[ "$RUNNER_KIND" == "python" ]]; then
  [[ -f "$RUNNER_PY" ]] || die "Missing ralph_runner.py in skill"
  ENDPOINT="$(json_get "$CONFIG" runner.endpoint)"
  [[ -z "$ENDPOINT" || "$ENDPOINT" == "null" ]] && ENDPOINT="https://localhost:20128/v1"
  API_KEY_ENV_VAR="$(json_get "$CONFIG" runner.api_key_env)"
  [[ -z "$API_KEY_ENV_VAR" || "$API_KEY_ENV_VAR" == "null" ]] && API_KEY_ENV_VAR="RALPH_API_KEY"
  API_KEY="${!API_KEY_ENV_VAR:-}"
  [[ -z "$API_KEY" ]] && API_KEY="${RALPH_API_KEY:-}"
  [[ -n "$API_KEY" ]] || die "No API key (env var $API_KEY_ENV_VAR or RALPH_API_KEY)"
  RUNNER_MAX_ROUNDS="$(json_get "$CONFIG" runner.max_rounds)"
  [[ "$RUNNER_MAX_ROUNDS" =~ ^[0-9]+$ ]] || RUNNER_MAX_ROUNDS=40
  RUNNER_MAX_TOKENS="$(json_get "$CONFIG" runner.max_tokens)"
  [[ "$RUNNER_MAX_TOKENS" =~ ^[0-9]+$ ]] || RUNNER_MAX_TOKENS=8192
elif [[ "$RUNNER_KIND" == "claude-tmux" ]]; then
  [[ -f "$RUNNER_CLAUDE" ]] || die "Missing ralph_runner_claude.sh in skill"
  command -v claude >/dev/null 2>&1 || die "claude CLI not found on PATH (required for claude-tmux oracle)"
  command -v tmux >/dev/null 2>&1 || die "tmux not found on PATH (required for claude-tmux oracle)"
  # The claude-tmux oracle doesn't need an API key — it uses the user's subscription.
elif [[ "$RUNNER_KIND" == "openhands-conversation" ]]; then
  # OpenHands-conversation oracle: drives the SAME per-user OpenHands
  # conversation as the main loop (PRD §9.1), reusing ralph_runner_openhands.sh.
  # No claude CLI, no tmux, no API key — only curl + jq + the user's JWT. The
  # runner already recognizes the RALPH_ORACLE_* marker family.
  [[ -f "$RUNNER_OH" ]] || die "Missing ralph_runner_openhands.sh in skill"
  command -v curl >/dev/null 2>&1 || die "curl not found on PATH (required for openhands-conversation oracle)"
  command -v jq   >/dev/null 2>&1 || die "jq not found on PATH (required for openhands-conversation oracle)"
else
  die "Unknown runner.kind: $RUNNER_KIND"
fi

ORACLE_PROMPT_SRC="$RALPH_PROMPTS/oracle.md"
[[ -f "$ORACLE_PROMPT_SRC" ]] || die "Missing prompts/oracle.md in skill"

# Log dir for this oracle invocation.
ORACLE_LOG_DIR=".ralph/questions/logs"
mkdir -p "$ORACLE_LOG_DIR"
TS="$(date +%Y%m%d-%H%M%S)"
ORACLE_LOG="$ORACLE_LOG_DIR/oracle-$TS-$(basename "$QUESTION_FILE" .md).log"
ORACLE_PROMPT_FILE="$ORACLE_LOG_DIR/oracle-$TS-$(basename "$QUESTION_FILE" .md).prompt.md"

{
  echo "# Ralph Oracle invocation @ $(ts_human)"
  echo "# Question file: $QUESTION_ABS"
  echo "# Project: $(json_get "$CONFIG" project_name)"
  echo "# Oracle model: $ORACLE_MODEL"
  echo ""
  echo "# Environment for the oracle:"
  echo "#   RALPH_QUESTION_FILE=$QUESTION_ABS"
  echo ""
  cat "$ORACLE_PROMPT_SRC"
} > "$ORACLE_PROMPT_FILE"

# Resolve oracle model: --oracle-model flag → loop.oracle_model → runner.model → cp/claude-opus-4-7.
oracle_model="$ORACLE_MODEL"
if [[ -z "$oracle_model" || "$oracle_model" == "auto" ]]; then
  oracle_model="$(json_get "$CONFIG" loop.oracle_model)"
fi
if [[ -z "$oracle_model" || "$oracle_model" == "null" || "$oracle_model" == "auto" ]]; then
  oracle_model="$(json_get "$CONFIG" runner.model)"
fi
if [[ -z "$oracle_model" || "$oracle_model" == "null" ]]; then
  oracle_model="cp/claude-opus-4-7"
fi

say "Oracle invoked for $(basename "$QUESTION_FILE") with runner=$RUNNER_KIND, model=$oracle_model"

# Dispatch on RUNNER_KIND. Both paths produce $ORACLE_LOG with the agent
# transcript + exit marker (RALPH_ORACLE_OK / DUPLICATE / FAIL).
if [[ "$RUNNER_KIND" == "python" ]]; then
  # Legacy path: API-based runner.
  RALPH_API_KEY="$API_KEY" \
  RALPH_QUESTION_FILE="$QUESTION_ABS" \
    python3 "$RUNNER_PY" \
      --prompt-file "$ORACLE_PROMPT_FILE" \
      --workspace "$PROJECT_ROOT" \
      --endpoint "$ENDPOINT" \
      --model "$oracle_model" \
      --max-rounds "$RUNNER_MAX_ROUNDS" \
      --max-tokens "$RUNNER_MAX_TOKENS" \
      --verbose \
      > "$ORACLE_LOG" 2>&1 || true
elif [[ "$RUNNER_KIND" == "claude-tmux" ]]; then
  # claude-tmux path: spawn an interactive claude inside a dedicated oracle tmux
  # session so it gets full MCP access (Sentinel, Obsidian, MemPalace) just like
  # the main agent. We tell claude where the question lives via the prompt.
  ORACLE_SESSION="ralph-oracle-$(date +%s)-$$"
  # Oracle is timeboxed shorter than main iterations — it's a single-shot Q&A.
  ORACLE_IDLE_SEC="$(json_get "$CONFIG" oracle.claude_idle_timeout_sec)"
  [[ "$ORACLE_IDLE_SEC" =~ ^[0-9]+$ ]] || ORACLE_IDLE_SEC=90
  ORACLE_TOTAL_SEC="$(json_get "$CONFIG" oracle.claude_total_timeout_sec)"
  [[ "$ORACLE_TOTAL_SEC" =~ ^[0-9]+$ ]] || ORACLE_TOTAL_SEC=600

  # Surface the question file to the oracle prompt via env (read by oracle.md).
  # Note: ralph_runner_claude.sh already recognizes RALPH_ORACLE_* exit markers
  # alongside RALPH_ITER_* ones (see EXIT_MARKERS at the top of that script).
  # Inherit the project's --chrome setting (default ON — same logic as the main
  # iteration agent in _loop_inner.sh).
  ORACLE_CHROME_RAW="$(json_get "$CONFIG" runner.claude_use_chrome)"
  ORACLE_CHROME_FLAG=(--chrome)
  case "$ORACLE_CHROME_RAW" in
    false|False|FALSE|0) ORACLE_CHROME_FLAG=() ;;
  esac
  RALPH_QUESTION_FILE="$QUESTION_ABS" \
  bash "$RUNNER_CLAUDE" \
    --prompt-file "$ORACLE_PROMPT_FILE" \
    --workspace "$PROJECT_ROOT" \
    --tmux-session-name "$ORACLE_SESSION" \
    --idle-timeout-sec "$ORACLE_IDLE_SEC" \
    --total-timeout-sec "$ORACLE_TOTAL_SEC" \
    "${ORACLE_CHROME_FLAG[@]}" \
    > "$ORACLE_LOG" 2>&1 || true
else
  # openhands-conversation path: drive the oracle turn through the SAME
  # per-user OpenHands conversation via ralph_runner_openhands.sh (PRD §9.1).
  # No claude, no tmux, no API key — only curl + jq + the user's JWT. The
  # runner reads runner.openhands (incl. the persisted conversation_id) from
  # the project config and recognizes the RALPH_ORACLE_* marker family.
  ORACLE_IDLE_SEC="$(json_get "$CONFIG" oracle.claude_idle_timeout_sec)"
  [[ "$ORACLE_IDLE_SEC" =~ ^[0-9]+$ ]] || ORACLE_IDLE_SEC=90
  ORACLE_TOTAL_SEC="$(json_get "$CONFIG" oracle.claude_total_timeout_sec)"
  [[ "$ORACLE_TOTAL_SEC" =~ ^[0-9]+$ ]] || ORACLE_TOTAL_SEC=600
  RALPH_QUESTION_FILE="$QUESTION_ABS" \
  bash "$RUNNER_OH" \
    --prompt-file "$ORACLE_PROMPT_FILE" \
    --workspace "$PROJECT_ROOT" \
    --idle-timeout-sec "$ORACLE_IDLE_SEC" \
    --total-timeout-sec "$ORACLE_TOTAL_SEC" \
    --verbose \
    > "$ORACLE_LOG" 2>&1 || true
fi

marker="$(grep -oE 'RALPH_ORACLE_(OK|DUPLICATE|FAIL)' "$ORACLE_LOG" | tail -1 || true)"
[[ -z "$marker" ]] && marker="RALPH_ORACLE_UNKNOWN"

ANSWER_BASENAME="$(basename "$QUESTION_FILE")"
ANSWER_FILE="$ANSWERED_DIR/$ANSWER_BASENAME"

case "$marker" in
  RALPH_ORACLE_OK)
    if [[ -f "$ANSWER_FILE" ]]; then
      say "Oracle answered: $(basename "$ANSWER_FILE") (log: $ORACLE_LOG)"
      # Belt-and-braces: if the oracle forgot to move the question, do it ourselves.
      if [[ -f "$QUESTION_FILE" ]]; then
        mv "$QUESTION_FILE" "$RESOLVED_DIR/$ANSWER_BASENAME"
      fi
      exit 0
    else
      warn "Oracle reported OK but no answer file at $ANSWER_FILE — see $ORACLE_LOG"
      exit 1
    fi
    ;;
  RALPH_ORACLE_DUPLICATE)
    say "Oracle found a duplicate prior answer; question moved to resolved/."
    [[ -f "$QUESTION_FILE" ]] && mv "$QUESTION_FILE" "$RESOLVED_DIR/$ANSWER_BASENAME"
    exit 0
    ;;
  *)
    warn "Oracle exit marker: $marker (log: $ORACLE_LOG)"
    warn "Question stays in pending/. Loop will pause."
    exit 2
    ;;
esac
