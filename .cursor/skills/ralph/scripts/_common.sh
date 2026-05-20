#!/usr/bin/env bash
# Common helpers sourced by all ralph_* scripts.

set -euo pipefail

RALPH_SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RALPH_TEMPLATES="$RALPH_SKILL_DIR/templates"
RALPH_PROMPTS="$RALPH_SKILL_DIR/prompts"

# Locate cursor-agent CLI.
find_cursor_agent() {
  if [[ -x "$HOME/.local/bin/cursor-agent" ]]; then
    echo "$HOME/.local/bin/cursor-agent"
  elif command -v cursor-agent >/dev/null 2>&1; then
    command -v cursor-agent
  else
    echo "ERROR: cursor-agent CLI not found in ~/.local/bin or PATH" >&2
    return 1
  fi
}

# Resolve project root.
# - If $1 is given and is a dir, use it.
# - Else, walk up from PWD looking for .ralph/, fall back to PWD.
resolve_project_root() {
  local arg="${1:-}"
  if [[ -n "$arg" && -d "$arg" ]]; then
    (cd "$arg" && pwd)
    return 0
  fi
  local dir="$PWD"
  while [[ "$dir" != "/" ]]; do
    if [[ -d "$dir/.ralph" ]]; then
      echo "$dir"
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  echo "$PWD"
}

require_ralph_initialized() {
  local root="$1"
  if [[ ! -d "$root/.ralph" ]]; then
    echo "ERROR: .ralph/ not found at $root — run ralph_init.sh first" >&2
    return 1
  fi
  if [[ ! -f "$root/.ralph/config.json" ]]; then
    echo "ERROR: $root/.ralph/config.json missing" >&2
    return 1
  fi
}

# Read a JSON field via python3 (more portable than requiring jq).
json_get() {
  local file="$1"
  local key="$2"
  python3 -c "
import json, sys
data = json.load(open('$file'))
keys = '''$key'''.split('.')
for k in keys:
    if isinstance(data, list):
        data = data[int(k)]
    else:
        data = data[k]
print(data if data is not None else '')
" 2>/dev/null || echo ""
}

# Set a JSON field.
json_set() {
  local file="$1"
  local key="$2"
  local value="$3"
  python3 -c "
import json
data = json.load(open('$file'))
keys = '''$key'''.split('.')
cur = data
for k in keys[:-1]:
    cur = cur[k]
val = '''$value'''
# Try to parse value as JSON literal for numbers/bools, else keep as string.
try:
    parsed = json.loads(val)
    cur[keys[-1]] = parsed
except (json.JSONDecodeError, ValueError):
    cur[keys[-1]] = val
json.dump(data, open('$file', 'w'), indent=2)
"
}

timestamp() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

ts_human() {
  date +"%Y-%m-%d %H:%M:%S"
}

# Count unchecked / checked boxes in tracker.md.
count_tasks() {
  local tracker="$1"
  if [[ ! -f "$tracker" ]]; then
    echo "0 0"
    return 0
  fi
  local unchecked checked
  unchecked=$(grep -cE '^\s*-\s*\[\s*\]' "$tracker" || true)
  checked=$(grep -cE '^\s*-\s*\[[xX]\]' "$tracker" || true)
  echo "$unchecked $checked"
}

# Pretty-print colored line.
say() {
  if [[ -t 1 ]]; then
    printf "\033[1;36m[ralph]\033[0m %s\n" "$*"
  else
    printf "[ralph] %s\n" "$*"
  fi
}

warn() {
  if [[ -t 2 ]]; then
    printf "\033[1;33m[ralph WARN]\033[0m %s\n" "$*" >&2
  else
    printf "[ralph WARN] %s\n" "$*" >&2
  fi
}

die() {
  if [[ -t 2 ]]; then
    printf "\033[1;31m[ralph ERROR]\033[0m %s\n" "$*" >&2
  else
    printf "[ralph ERROR] %s\n" "$*" >&2
  fi
  exit 1
}
