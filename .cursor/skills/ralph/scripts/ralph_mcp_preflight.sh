#!/usr/bin/env bash
# ralph_mcp_preflight.sh — verify Claude MCP servers are reachable BEFORE
# starting the Ralph loop. Fails fast so we don't waste iterations on an
# MCP that's down.
#
# Reads .ralph/config.json:
#   runner.mcps.required = ["sentinel", "mempalace", ...]   (must be reachable; else exit 2)
#   runner.mcps.optional = ["obsidian", ...]                (warn if down, but proceed)
#
# Behavior:
#   - If runner.kind == "python": skip MCP preflight (Python runner has no MCP).
#   - If runner.kind == "claude-tmux": run `claude mcp list` once, parse health.
#   - For each required MCP not in the "✓ Connected" output → fatal exit 2.
#   - For each optional MCP not Connected → warn but exit 0.
#
# Exit codes:
#   0 — all required MCPs healthy (or no preflight needed)
#   2 — one or more required MCPs down

set -uo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source shared helpers (json_get etc.)
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
VERBOSE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --verbose) VERBOSE=1; shift ;;
    -h|--help)
      sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "[$SCRIPT_NAME] unknown flag: $1" >&2; exit 2 ;;
  esac
done

# Default project root: find nearest .ralph ancestor
if [[ -z "$PROJECT_ROOT" ]]; then
  d="$PWD"
  while [[ "$d" != "/" ]]; do
    if [[ -d "$d/.ralph" ]]; then PROJECT_ROOT="$d"; break; fi
    d="$(dirname "$d")"
  done
fi
[[ -n "$PROJECT_ROOT" ]] || { echo "[$SCRIPT_NAME] no .ralph found; pass --project-root" >&2; exit 2; }
PROJECT_ROOT="$(cd "$PROJECT_ROOT" && pwd)"
CONFIG="$PROJECT_ROOT/.ralph/config.json"
[[ -f "$CONFIG" ]] || { echo "[$SCRIPT_NAME] config.json not found at $CONFIG" >&2; exit 2; }

log() { [[ "$VERBOSE" -eq 1 ]] && echo "[$SCRIPT_NAME] $*" >&2; return 0; }

# Read runner kind
RUNNER_KIND="$(json_get "$CONFIG" runner.kind)"
[[ -z "$RUNNER_KIND" || "$RUNNER_KIND" == "null" ]] && RUNNER_KIND="python"

if [[ "$RUNNER_KIND" != "claude-tmux" ]]; then
  log "runner.kind = '$RUNNER_KIND' (not claude-tmux); skipping MCP preflight"
  echo "[$SCRIPT_NAME] runner=$RUNNER_KIND — MCP preflight skipped"
  exit 0
fi

# Verify claude CLI is available
if ! command -v claude >/dev/null; then
  echo "[$SCRIPT_NAME ERROR] runner=claude-tmux but 'claude' CLI not found in PATH" >&2
  exit 2
fi

# Read required + optional MCPs from config (JSON arrays)
read_mcp_array() {
  local key="$1"
  python3 -c "
import json, sys
with open('$CONFIG') as f:
    cfg = json.load(f)
v = cfg
for part in '$key'.split('.'):
    if isinstance(v, dict):
        v = v.get(part, [])
    else:
        v = []
        break
if isinstance(v, list):
    for item in v:
        print(item)
"
}

REQUIRED_MCPS=()
OPTIONAL_MCPS=()
while IFS= read -r line; do
  [[ -n "$line" ]] && REQUIRED_MCPS+=("$line")
done < <(read_mcp_array "runner.mcps.required")
while IFS= read -r line; do
  [[ -n "$line" ]] && OPTIONAL_MCPS+=("$line")
done < <(read_mcp_array "runner.mcps.optional")

# Default required = sentinel if config didn't declare any (sensible default)
if [[ ${#REQUIRED_MCPS[@]} -eq 0 && ${#OPTIONAL_MCPS[@]} -eq 0 ]]; then
  REQUIRED_MCPS=("sentinel")
  OPTIONAL_MCPS=("obsidian" "mempalace")
  log "no MCPs declared in config; using defaults: required=sentinel optional=obsidian,mempalace"
fi

echo "[$SCRIPT_NAME] runner=claude-tmux"
echo "[$SCRIPT_NAME] required MCPs:  ${REQUIRED_MCPS[*]:-(none)}"
echo "[$SCRIPT_NAME] optional MCPs:  ${OPTIONAL_MCPS[*]:-(none)}"
echo ""

# Run `claude mcp list` and parse it
echo "[$SCRIPT_NAME] running 'claude mcp list' (this connects to each server briefly)..."
MCP_LIST_OUTPUT="$(claude mcp list 2>&1)"
log "raw output:"
log "$MCP_LIST_OUTPUT"

# Parse: lines look like:  "sentinel: node /path/main.js - ✓ Connected"  or "... - ✗ Failed to connect"
# Bash 3.2 (Mac default) doesn't support assoc arrays, so we use a simple
# helper function that re-parses the output for each lookup. Fine — N is small.
mcp_status() {
  local target="$1"
  echo "$MCP_LIST_OUTPUT" | while IFS= read -r line; do
    if [[ "$line" =~ ^([a-zA-Z0-9_-]+):.*-\ (.+)$ ]]; then
      name="${BASH_REMATCH[1]}"
      status="${BASH_REMATCH[2]}"
      if [[ "$name" == "$target" ]]; then
        if echo "$status" | grep -qE '✓|Connected'; then
          echo "ok"
        else
          echo "fail:$status"
        fi
        return
      fi
    fi
  done
  # Not found in any line
  return
}

# Verify each required + optional
FAILED_REQUIRED=()
FAILED_OPTIONAL=()

for mcp in "${REQUIRED_MCPS[@]:-}"; do
  [[ -z "$mcp" ]] && continue
  status="$(mcp_status "$mcp")"
  [[ -z "$status" ]] && status="missing"
  if [[ "$status" == "ok" ]]; then
    echo "  ✓ $mcp (required)"
  else
    echo "  ✗ $mcp (required) — $status"
    FAILED_REQUIRED+=("$mcp")
  fi
done

# Iterate optional MCPs (use ${arr[@]:-} pattern so bash 3.2 doesn't choke on empty arrays under set -u)
for mcp in "${OPTIONAL_MCPS[@]:-}"; do
  [[ -z "$mcp" ]] && continue
  status="$(mcp_status "$mcp")"
  [[ -z "$status" ]] && status="missing"
  if [[ "$status" == "ok" ]]; then
    echo "  ✓ $mcp (optional)"
  else
    echo "  ⚠ $mcp (optional) — $status"
    FAILED_OPTIONAL+=("$mcp")
  fi
done

echo ""
# bash 3.2 + set -u: use ${arr[@]:+expansion} guard to avoid unbound var on empty
n_failed_req=${#FAILED_REQUIRED[@]}
n_failed_opt=${#FAILED_OPTIONAL[@]}

if [[ "$n_failed_req" -gt 0 ]]; then
  echo "[$SCRIPT_NAME ERROR] $n_failed_req required MCP(s) DOWN: ${FAILED_REQUIRED[*]}" >&2
  echo "[$SCRIPT_NAME ERROR] start the missing servers (e.g. open Obsidian, start Sentinel core)" >&2
  echo "[$SCRIPT_NAME ERROR] or downgrade them from 'required' to 'optional' in .ralph/config.json" >&2
  echo "[$SCRIPT_NAME ERROR] then re-run the loop." >&2
  exit 2
fi

if [[ "$n_failed_opt" -gt 0 ]]; then
  echo "[$SCRIPT_NAME WARN] $n_failed_opt optional MCP(s) down: ${FAILED_OPTIONAL[*]}"
  echo "[$SCRIPT_NAME WARN] loop will proceed; iterations may skip features that need these MCPs."
fi

echo "[$SCRIPT_NAME] MCP preflight passed."
exit 0
