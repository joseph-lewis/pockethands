#!/usr/bin/env bash
# ralph_status.sh — print current loop state, last iter outcome, and tracker progress.
#
# Usage: ralph_status.sh [--project-root <path>] [--tail N]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
TAIL_LINES=40

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --tail) TAIL_LINES="$2"; shift 2 ;;
    *) die "Unknown flag: $1" ;;
  esac
done

PROJECT_ROOT="$(resolve_project_root "$PROJECT_ROOT")"
require_ralph_initialized "$PROJECT_ROOT"
cd "$PROJECT_ROOT"

CONFIG=".ralph/config.json"
STATE=".ralph/state.json"
TRACKER=".ralph/tracker.md"

read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
total=$((unchecked + checked))

PROJECT_NAME="$(json_get "$CONFIG" project_name)"
BRANCH="$(json_get "$CONFIG" branch)"
STACK="$(json_get "$CONFIG" stack)"
STATUS="$(json_get "$STATE" status)"
CURRENT_ITER="$(json_get "$STATE" current_iter)"
TOTAL_ITERS="$(json_get "$STATE" total_iters_run)"
LAST_ITER_AT="$(json_get "$STATE" last_iter_at)"
LAST_PID="$(json_get "$STATE" last_pid)"
CONSECUTIVE_FAILURES="$(json_get "$STATE" consecutive_failures)"

cat <<EOF
============================== Ralph Status ==============================
Project:        $PROJECT_NAME ($PROJECT_ROOT)
Branch:         $(git branch --show-current 2>/dev/null || echo '(no git)')   (config: $BRANCH)
Stack:          $STACK
Status:         $STATUS
Tasks:          $checked / $total done   (${unchecked} unchecked)
Iter:           $CURRENT_ITER (total run: $TOTAL_ITERS)
Last iter at:   $LAST_ITER_AT
Last PID:       $LAST_PID  $(if [[ -n "$LAST_PID" && "$LAST_PID" != "null" ]] && kill -0 "$LAST_PID" 2>/dev/null; then echo '(alive)'; else echo '(not running)'; fi)
Consec fails:   $CONSECUTIVE_FAILURES
==========================================================================
EOF

LATEST_ITER_DIR="$(ls -1d .ralph/iterations/iter-* 2>/dev/null | sort | tail -1 || true)"
if [[ -n "$LATEST_ITER_DIR" ]]; then
  echo ""
  echo "Latest iteration: $LATEST_ITER_DIR"
  if [[ -f "$LATEST_ITER_DIR/exit_marker.txt" ]]; then
    echo "  Exit marker: $(cat "$LATEST_ITER_DIR/exit_marker.txt")"
  fi
  if [[ -f "$LATEST_ITER_DIR/agent.log" ]]; then
    echo ""
    echo "Last $TAIL_LINES lines of agent.log:"
    echo "--------------------------------------------------------------------"
    tail -n "$TAIL_LINES" "$LATEST_ITER_DIR/agent.log"
  fi
fi

if [[ -f ".ralph/iterations/runner.log" ]]; then
  echo ""
  echo "Last 10 lines of runner.log:"
  echo "--------------------------------------------------------------------"
  tail -n 10 .ralph/iterations/runner.log
fi
