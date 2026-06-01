#!/usr/bin/env bash
# ralph_oracle.sh — the openhands-conversation ORACLE arm (PRD §4.3 / tracker T4).
#
# Invoked by ralph_answer_question.sh's oracle_via_openhands(). It runs the
# escalated-question oracle turn inside the SAME per-user JWT-isolated sandbox as
# the worker, but with two deliberate differences from the per-iter worker runner
# (ralph_runner_openhands.sh):
#
#   1. The turn's model is the ORACLE LlmProfile —
#      runner.openhands.oracle_profile_name (resolved per PRD §4.2:
#      oracle setting → worker setting → active) — NOT the worker's profile_name.
#      Selecting a different oracle profile inherently selects its model+base_url+
#      api_key server-side (no new credential plumbing).
#   2. A DEDICATED oracle conversation is used —
#      runner.openhands.oracle_conversation_id — separate from the worker's
#      runner.openhands.conversation_id, so oracle turns never pollute the
#      worker's transcript and vice-versa.
#
# The user JWT (RALPH_OH_JWT) is the SAME as the worker's: per-user isolation is
# by JWT, not by model (PRD §4.3). The JWT is NEVER logged (PRD §8.6).
#
# The oracle NEVER writes code — it only answers the question.
#
# Usage: ralph_oracle.sh <project_dir> <question_file>
#
# Output contract (same shape as ralph_runner_openhands.sh):
#   stdout      assistant message bodies streamed as they arrive
#   last line   a RALPH_ORACLE_(OK|DUPLICATE|FAIL) marker, or a transient
#               RALPH_API_OFFLINE: / RALPH_BLOCKED: marker the caller classifies.
#   exit code   0 on clean termination (marker emitted).
#
# Test seams (mirror ralph_runner_openhands.sh):
#   RALPH_OH_ORACLE_LIB=1   source this file for its functions WITHOUT running.
#   RALPH_OH_CURL_BIN=...    override the curl binary with a test double.
#
# Bash 3.2 compatible (macOS /bin/bash): no associative arrays, no mapfile, no
# ${var^^}, no ${!x:-} indirection-with-default.

set -uo pipefail

ORACLE_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Reuse the worker runner's HTTP plumbing as a library: oh_curl, oh_check_status,
# oh_poll_loop, oh_detect_marker, oh_now_iso, the OH_* globals, and the shared
# RALPH_OH_CURL_BIN seam. RALPH_OH_RUNNER_LIB=1 makes the runner define its
# functions WITHOUT executing oh_main.
RALPH_OH_RUNNER_LIB=1
export RALPH_OH_RUNNER_LIB
# shellcheck source=ralph_runner_openhands.sh
. "$ORACLE_SCRIPT_DIR/ralph_runner_openhands.sh"

# ---------------------------------------------------------------------------
# Compose the oracle prompt: the oracle.md contract + the PRD + the question.
# (Tracker T5 extends this with tracker/journal/guardrails/<USER_PAST_DECISIONS>
# slices; T4 keeps the base composition.)
# ---------------------------------------------------------------------------
oh_oracle_compose_prompt() {
  local pdir="$1" qfile="$2"
  local tmpl="$ORACLE_SCRIPT_DIR/../prompts/oracle.md"
  local prd="$pdir/.ralph/prd.md"
  {
    [[ -f "$tmpl" ]] && cat "$tmpl"
    printf '\n\n---\n\n## The PRD (for context)\n\n'
    [[ -f "$prd" ]] && cat "$prd"
    printf '\n\n---\n\n## The question to answer\n\n'
    cat "$qfile"
  }
}

# ---------------------------------------------------------------------------
# Create a fresh ORACLE conversation; persist its id into
# runner.openhands.oracle_conversation_id (NOT the worker's conversation_id).
# Sets OH_CONV_ID on success.
# ---------------------------------------------------------------------------
oh_oracle_create_conversation() {
  local base="$1" repo="$2" branch="$3" prof="$4" sys="$5" prompt="$6" ws="$7" cfg="$8"
  local payload id tmp
  payload="$(jq -n \
    --arg repo "$repo" --arg branch "$branch" --arg model "$prof" \
    --arg sys "$sys" --arg title "Ralph oracle: $(basename "$ws")" --arg text "$prompt" \
    '{
       selected_repository:   (if $repo   == "" then null else $repo   end),
       selected_branch:       (if $branch == "" then null else $branch end),
       git_provider:          "github",
       llm_model:             (if $model  == "" then null else $model  end),
       system_message_suffix: (if $sys    == "" then null else $sys    end),
       title: $title,
       initial_message: { role: "user", content: [{type:"text", text:$text}] },
       trigger: "user"
     }')"
  if ! oh_curl POST "$base/api/v1/app-conversations" "$payload"; then
    echo "RALPH_API_OFFLINE: oracle create-conversation curl failed"; return 1
  fi
  oh_check_status "oracle create-conversation" || return 1
  id="$(printf '%s' "$OH_BODY" | jq -r '.id // .conversation_id // empty' 2>/dev/null)"
  if [[ -z "$id" || "$id" == "null" ]]; then
    echo "RALPH_BLOCKED: no conversation_id in oracle create response"; return 1
  fi
  OH_CONV_ID="$id"
  tmp="$(mktemp)"; jq --arg id "$id" '.runner.openhands.oracle_conversation_id = $id' "$cfg" >"$tmp" && mv "$tmp" "$cfg"
  log "created oracle conversation $id"
  return 0
}

# ---------------------------------------------------------------------------
# Resume the existing ORACLE conversation with a user-turn.
# ---------------------------------------------------------------------------
oh_oracle_send_message() {
  local base="$1" conv_id="$2" prompt="$3"
  local payload
  payload="$(jq -n --arg text "$prompt" '{ role:"user", content:[{type:"text",text:$text}], run:true }')"
  if ! oh_curl POST "$base/api/v1/app-conversations/$conv_id/send-message" "$payload"; then
    echo "RALPH_API_OFFLINE: oracle send-message curl failed"; return 1
  fi
  oh_check_status "oracle send-message" || return 1
  log "resumed oracle conversation $conv_id"
  return 0
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
oh_oracle_main() {
  local PROJECT_DIR="${1:-}" QUESTION_FILE="${2:-}"
  [[ -n "$PROJECT_DIR" ]]   || { err "usage: ralph_oracle.sh <project_dir> <question_file>"; return 2; }
  [[ -d "$PROJECT_DIR" ]]   || { err "project dir not found: $PROJECT_DIR"; return 2; }
  [[ -n "$QUESTION_FILE" ]] || { err "usage: ralph_oracle.sh <project_dir> <question_file>"; return 2; }
  [[ -f "$QUESTION_FILE" ]] || { err "question file not found: $QUESTION_FILE"; return 2; }
  command -v jq >/dev/null  || { err "jq required for openhands-conversation oracle arm"; return 2; }

  local cfg="$PROJECT_DIR/.ralph/config.json"
  [[ -f "$cfg" ]] || { err "config not found: $cfg"; return 2; }

  local base oracle_prof repo branch oracle_conv poll jwt_env sys_suffix
  base="$(jq -r '.runner.openhands.base_url // empty' "$cfg")"
  oracle_prof="$(jq -r '.runner.openhands.oracle_profile_name // empty' "$cfg")"
  repo="$(jq -r '.runner.openhands.selected_repository // empty' "$cfg")"
  branch="$(jq -r '.runner.openhands.selected_branch // empty' "$cfg")"
  oracle_conv="$(jq -r '.runner.openhands.oracle_conversation_id // empty' "$cfg")"
  poll="$(jq -r '.runner.openhands.poll_interval_sec // 2' "$cfg")"
  jwt_env="$(jq -r '.runner.openhands.jwt_env // "RALPH_OH_JWT"' "$cfg")"
  sys_suffix="$(jq -r '.runner.openhands.system_message_suffix // empty' "$cfg")"
  [[ "$poll" =~ ^[0-9]+$ ]] || poll=2

  # Oracle is single-shot Q&A → use the shorter oracle.* timeboxes when present,
  # else the runner.openhands.* values, else conservative defaults.
  local idle_timeout total_timeout
  idle_timeout="$(jq -r '.oracle.claude_idle_timeout_sec // .runner.openhands.idle_timeout_sec // 90' "$cfg")"
  total_timeout="$(jq -r '.oracle.claude_total_timeout_sec // .runner.openhands.total_timeout_sec // 600' "$cfg")"
  [[ "$idle_timeout"  =~ ^[0-9]+$ ]] || idle_timeout=90
  [[ "$total_timeout" =~ ^[0-9]+$ ]] || total_timeout=600

  # Resolve the JWT via the configured env var name (bash-3.2-safe indirection).
  if [[ ! "$jwt_env" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "RALPH_BLOCKED: invalid jwt_env name in config"; return 0
  fi
  eval "OH_JWT=\${$jwt_env:-}"
  if [[ -z "$OH_JWT" ]]; then
    echo "RALPH_BLOCKED: $jwt_env not set"; return 0
  fi
  [[ -n "$base" ]] || { echo "RALPH_BLOCKED: runner.openhands.base_url not set"; return 0; }

  local prompt
  prompt="$(oh_oracle_compose_prompt "$PROJECT_DIR" "$QUESTION_FILE")"

  local conv_id
  if [[ -z "$oracle_conv" || "$oracle_conv" == "null" ]]; then
    oh_oracle_create_conversation "$base" "$repo" "$branch" "$oracle_prof" "$sys_suffix" "$prompt" "$PROJECT_DIR" "$cfg" || return 0
    conv_id="$OH_CONV_ID"
  else
    conv_id="$oracle_conv"
    oh_oracle_send_message "$base" "$conv_id" "$prompt" || return 0
  fi

  oh_poll_loop "$base" "$conv_id" "$poll" "$idle_timeout" "$total_timeout"
  return 0
}

# Run unless sourced as a library for unit testing.
if [[ "${RALPH_OH_ORACLE_LIB:-0}" != "1" ]]; then
  oh_oracle_main "$@"
  exit $?
fi
