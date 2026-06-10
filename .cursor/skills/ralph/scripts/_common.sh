#!/usr/bin/env bash
# Common helpers sourced by all ralph_* scripts.

set -euo pipefail

RALPH_SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RALPH_TEMPLATES="$RALPH_SKILL_DIR/templates"
RALPH_PROMPTS="$RALPH_SKILL_DIR/prompts"

# Git-worktree isolation helpers (wt_*). Lets a loop run in its own worktree dir
# on its own branch without ever touching the user's main Cursor checkout. See
# _worktree.sh for the full rationale. Sourced defensively (older installs that
# lack the file still work — worktree mode is simply unavailable there).
if [[ -f "$RALPH_SKILL_DIR/scripts/_worktree.sh" ]]; then
  # shellcheck source=_worktree.sh
  source "$RALPH_SKILL_DIR/scripts/_worktree.sh"
fi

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

# Set a JSON field (dotted key). Auto-creates missing intermediate objects and
# writes atomically (tmp file + os.replace) so a crash can't leave a half-written
# state.json. Value is parsed as a JSON literal when possible (numbers/bools/
# null/objects), else stored as a string. Safe for top-level OR nested keys.
json_set() {
  local file="$1"
  local key="$2"
  local value="$3"
  RALPH_JSON_FILE="$file" RALPH_JSON_KEY="$key" RALPH_JSON_VALUE="$value" python3 -c "
import json, os, tempfile
f = os.environ['RALPH_JSON_FILE']
key = os.environ['RALPH_JSON_KEY']
val = os.environ['RALPH_JSON_VALUE']
with open(f) as fh:
    data = json.load(fh)
keys = key.split('.')
cur = data
for k in keys[:-1]:
    # Auto-create missing intermediate dicts so setting a brand-new nested key works.
    if not isinstance(cur, dict) or k not in cur or not isinstance(cur[k], (dict, list)):
        cur[k] = {}
    cur = cur[k]
# Parse value as a JSON literal for numbers/bools/null/objects, else keep string.
try:
    parsed = json.loads(val)
    cur[keys[-1]] = parsed
except (json.JSONDecodeError, ValueError):
    cur[keys[-1]] = val
# Atomic write: tmp in same dir + replace.
d = os.path.dirname(os.path.abspath(f)) or '.'
fd, tmp = tempfile.mkstemp(dir=d, prefix='.json_set.', suffix='.tmp')
try:
    with os.fdopen(fd, 'w') as out:
        json.dump(data, out, indent=2)
    os.replace(tmp, f)
except Exception:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
"
}

# ---------------------------------------------------------------------------
# Shared claude-tmux login probe (single source of truth for preflight +
# watchdog auto-re-arm). Returns 0 if `claude` is logged in inside a
# tmux-forked shell (macOS Keychain reachable), 1 if walled ("Not logged in").
#
# On non-Darwin (WSL/Linux) there is no Keychain wall → always 0.
#
# TEST OVERRIDE: set RALPH_FAKE_LOGIN_STATE=ok|walled to short-circuit the real
# tmux probe so unit tests never spawn tmux or touch the real Keychain.
#
# Arg: $1 = project_root (used as the throwaway session's cwd; optional).
# ---------------------------------------------------------------------------
ralph_claude_login_ok() {
  local project_root="${1:-$PWD}"

  # Test override — highest precedence.
  case "${RALPH_FAKE_LOGIN_STATE:-}" in
    ok)     return 0 ;;
    walled) return 1 ;;
  esac

  # No Keychain wall off macOS.
  [[ "$(uname -s)" == "Darwin" ]] || return 0

  command -v tmux   >/dev/null 2>&1 || return 0   # can't probe → assume ok (preflight handles real absence)
  command -v claude >/dev/null 2>&1 || return 0

  local sess pane
  sess="ralph-loginchk-${$}-${RANDOM}"
  tmux new-session -d -s "$sess" -x 200 -y 50 -c "$project_root" 2>/dev/null || return 0
  sleep 1
  tmux send-keys -t "$sess" "claude --permission-mode bypassPermissions" Enter 2>/dev/null || true
  sleep 9
  pane="$(tmux capture-pane -t "$sess" -p 2>/dev/null || echo "")"
  tmux kill-session -t "$sess" 2>/dev/null || true

  if echo "$pane" | grep -qiE 'Not logged in|Run /login'; then
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Watchdog auth auto-re-arm (shared by ralph_watchdog.sh + ralph_watchdog_daemon.sh
# so the two can't drift). For a project parked at status=awaiting_human with
# hold_reason=claude_auth, check whether the tmux-claude login is healthy again:
#   - still walled  -> return 1 (caller stays parked, does NOT notify)
#   - healthy again -> clear the hold (status->idle, drop hold_* + notified
#                      marker), send ONE "resumed" push, return 0 so the caller
#                      falls through to its normal REVIVE path this same tick.
#
# Honours RALPH_DISABLE_AUTH_REARM=1 kill-switch (returns 1 = stay parked).
# Cost guard: the caller MUST only invoke this for projects actually parked on
# claude_auth, so healthy/other projects pay zero probe cost (see T7).
#
# Args: $1 = project_root
# Returns: 0 = re-armed (proceed to revive), 1 = stay parked
# Echoes a short log line to stdout for the watchdog to record.
# ---------------------------------------------------------------------------
ralph_auth_rearm_if_healthy() {
  local project_root="$1"
  local state="$project_root/.ralph/state.json"
  local notified_marker="$project_root/.ralph/holds/claude_auth.notified"

  # Kill-switch: fall back to park-only (today's behaviour, minus the thrash).
  [[ "${RALPH_DISABLE_AUTH_REARM:-0}" == "1" ]] && return 1

  # Probe login (honours RALPH_FAKE_LOGIN_STATE in tests).
  if ! ralph_claude_login_ok "$project_root"; then
    return 1   # still walled — stay parked, no notification
  fi

  # Healthy again — clear the hold.
  json_set "$state" status      "idle"
  json_set "$state" hold_reason ""
  json_set "$state" hold_note   ""
  json_set "$state" hold_cleared_at "$(timestamp)"
  rm -f "$notified_marker" 2>/dev/null || true

  # One positive "resumed" push (best-effort; never blocks).
  local notify_bin project_name
  notify_bin="${RALPH_NOTIFY_BIN:-gocode-notify}"
  project_name="$(basename "$project_root")"
  if command -v "$notify_bin" >/dev/null 2>&1; then
    "$notify_bin" send \
      --kind loop_resumed \
      --source ralph \
      --project "$project_name" \
      --title "Ralph resumed — login restored" \
      --body "claude login is healthy again; the loop is resuming automatically." \
      >/dev/null 2>&1 || true
  fi

  echo "auto-re-arm: claude login healthy again for $project_root — hold cleared, resuming"
  return 0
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
