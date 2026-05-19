#!/usr/bin/env bash
# ralph_stop.sh — request graceful stop of a running Ralph loop.
#
# Drops .ralph/STOP. The loop driver detects this between iterations and exits.
# Does NOT kill the in-flight cursor-agent — that iteration finishes first
# (so the tracker / journal stay consistent).
#
# Usage: ralph_stop.sh [--project-root <path>] [--force]
#   --force: also SIGTERM the recorded PID (use only if loop is hung).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
FORCE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --force) FORCE=1; shift ;;
    *) die "Unknown flag: $1" ;;
  esac
done

PROJECT_ROOT="$(resolve_project_root "$PROJECT_ROOT")"
require_ralph_initialized "$PROJECT_ROOT"
cd "$PROJECT_ROOT"

STATE=".ralph/state.json"
STOP_FILE=".ralph/STOP"

touch "$STOP_FILE"
json_set "$STATE" "stop_requested" "true"
say "Stop requested ($STOP_FILE created). Loop will exit after the current iter."

if [[ "$FORCE" -eq 1 ]]; then
  LAST_PID="$(json_get "$STATE" last_pid)"
  if [[ -n "$LAST_PID" && "$LAST_PID" != "null" ]] && kill -0 "$LAST_PID" 2>/dev/null; then
    warn "Sending SIGTERM to PID $LAST_PID"
    kill -TERM "$LAST_PID" || true
    sleep 2
    if kill -0 "$LAST_PID" 2>/dev/null; then
      warn "PID $LAST_PID still alive; sending SIGKILL"
      kill -KILL "$LAST_PID" || true
    fi
    json_set "$STATE" "status" "killed"
  else
    warn "No live PID recorded — nothing to force-kill."
  fi
fi
