#!/usr/bin/env bash
# ralph_runner_claude.sh — per-iteration runner that drives Claude Code
# interactively inside tmux. Drop-in replacement for ralph_runner.py.
#
# Why this exists: claude -p (headless) is moving to credit billing, but
# interactive `claude` uses the Claude Max subscription. By driving Claude
# inside tmux with send-keys and scraping the pane, we get full MCP access,
# all Claude Code tools, and subscription billing — all per-iter fresh
# context (new tmux session per iter = new Claude session = new context).
#
# Contract (compatible with ralph_runner.py so _loop_inner.sh doesn't change):
#   Required:
#     --prompt-file <PATH>      # the per-iter prompt the agent must follow
#     --workspace <DIR>         # absolute path to project root
#   Optional:
#     --tmux-session-name <NAME>   default: ralph-iter-$(basename $(dirname prompt))
#     --idle-timeout-sec <N>       default: 300  (pane unchanged for this long → kill)
#     --total-timeout-sec <N>      default: 1800 (10x idle → kill regardless)
#     --poll-interval-sec <N>      default: 10   (how often to inspect pane)
#     --pane-size <COLSxROWS>      default: 220x60
#     --skip-trust-prompt          (assume already trusted — skip the "1+Enter" step)
#     --verbose                    log every state transition to stderr
#     --keep-session               don't kill tmux session on exit (debugging)
#     --chrome                     spawn claude with --chrome (Claude for Chrome
#                                  extension; gives access to your real browser
#                                  with logins/cookies). Off by default.
#
# Exit codes (same as ralph_runner.py):
#   0   exit marker found cleanly (RALPH_ITER_OK etc.)
#   1   max-rounds-equivalent / unknown exit / scraper confused
#   2   fatal config error (tmux missing, claude missing, prompt-file missing)
#   124 timed out (idle or total)
#
# stdout: the final assistant message captured from the pane (last 200 lines).
# stderr: structured log of what the runner saw.

set -uo pipefail

SCRIPT_NAME="$(basename "$0")"

# -------- Defaults --------
PROMPT_FILE=""
WORKSPACE=""
TMUX_SESSION=""
IDLE_TIMEOUT_SEC=300
TOTAL_TIMEOUT_SEC=1800
POLL_INTERVAL_SEC=10
PANE_COLS=220
PANE_ROWS=60
SKIP_TRUST=0
VERBOSE=0
KEEP_SESSION=0
USE_CHROME=0          # set via --chrome (opt-in: requires Claude for Chrome extension)

# Exit markers we look for in the pane.
EXIT_MARKERS=(
  "RALPH_ITER_OK"
  "RALPH_ITER_FAIL"
  "RALPH_QUESTION"
  "RALPH_ALL_DONE"
  "RALPH_WRONG_BRANCH"
  "RALPH_BLOCKED"
  "RALPH_ORACLE_OK"
  "RALPH_ORACLE_DUPLICATE"
  "RALPH_ORACLE_FAIL"
)

# Build a regex that matches any marker, anchored on its own line so we don't
# accidentally match e.g. a help string inside Claude's TUI that mentions the
# token "RALPH_ITER_OK".
EXIT_MARKER_RE='\b(RALPH_(ITER_OK|ITER_FAIL|QUESTION|ALL_DONE|WRONG_BRANCH|BLOCKED|ORACLE_OK|ORACLE_DUPLICATE|ORACLE_FAIL))\b'

# -------- Arg parsing --------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --prompt-file) PROMPT_FILE="$2"; shift 2 ;;
    --workspace) WORKSPACE="$2"; shift 2 ;;
    --tmux-session-name) TMUX_SESSION="$2"; shift 2 ;;
    --idle-timeout-sec) IDLE_TIMEOUT_SEC="$2"; shift 2 ;;
    --total-timeout-sec) TOTAL_TIMEOUT_SEC="$2"; shift 2 ;;
    --poll-interval-sec) POLL_INTERVAL_SEC="$2"; shift 2 ;;
    --pane-size)
      IFS='x' read -r PANE_COLS PANE_ROWS <<<"$2"
      shift 2
      ;;
    --skip-trust-prompt) SKIP_TRUST=1; shift ;;
    --verbose) VERBOSE=1; shift ;;
    --keep-session) KEEP_SESSION=1; shift ;;
    --chrome) USE_CHROME=1; shift ;;
    -h|--help)
      sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "[$SCRIPT_NAME] ERROR unknown flag: $1" >&2
      exit 2
      ;;
  esac
done

# -------- Logging helpers --------
log() { [[ "$VERBOSE" -eq 1 ]] && echo "[$SCRIPT_NAME] $*" >&2; return 0; }
err() { echo "[$SCRIPT_NAME ERROR] $*" >&2; }

# -------- Validate --------
[[ -n "$PROMPT_FILE" ]] || { err "--prompt-file is required"; exit 2; }
[[ -f "$PROMPT_FILE" ]] || { err "prompt file not found: $PROMPT_FILE"; exit 2; }
[[ -n "$WORKSPACE" ]] || { err "--workspace is required"; exit 2; }
[[ -d "$WORKSPACE" ]] || { err "workspace dir not found: $WORKSPACE"; exit 2; }

# Resolve absolute paths
PROMPT_FILE="$(cd "$(dirname "$PROMPT_FILE")" && pwd)/$(basename "$PROMPT_FILE")"
WORKSPACE="$(cd "$WORKSPACE" && pwd)"

# Tooling
command -v tmux >/dev/null || { err "tmux not installed (brew install tmux)"; exit 2; }
command -v claude >/dev/null || { err "claude CLI not installed (npm i -g @anthropic-ai/claude-code)"; exit 2; }

# Auto-name session if not provided. Pattern: ralph-<basename of iter dir>
if [[ -z "$TMUX_SESSION" ]]; then
  iter_dir_name="$(basename "$(dirname "$PROMPT_FILE")")"
  TMUX_SESSION="ralph-${iter_dir_name}-$$"
fi

log "prompt:       $PROMPT_FILE"
log "workspace:    $WORKSPACE"
log "tmux session: $TMUX_SESSION"
log "pane size:    ${PANE_COLS}x${PANE_ROWS}"
log "idle/total:   ${IDLE_TIMEOUT_SEC}s / ${TOTAL_TIMEOUT_SEC}s"

# -------- Cleanup trap --------
cleanup() {
  local rc=$?
  if [[ "$KEEP_SESSION" -eq 1 ]]; then
    log "keep-session flag: leaving '$TMUX_SESSION' alive"
  else
    tmux kill-session -t "$TMUX_SESSION" 2>/dev/null
  fi
  return $rc
}
trap cleanup EXIT

# -------- Helpers --------
session_exists() { tmux has-session -t "$TMUX_SESSION" 2>/dev/null; }

# Capture the WHOLE scrollback of the pane (max 500 lines backward).
# Strips ANSI escapes so our regex matching is reliable.
capture_pane() {
  tmux capture-pane -t "$TMUX_SESSION" -p -S -500 2>/dev/null \
    | sed -E $'s/\x1b\\[[0-9;]*[A-Za-z]//g'
}

# Send a single line of input + Enter (claude needs Enter to submit a prompt).
send_line() {
  tmux send-keys -t "$TMUX_SESSION" "$1" Enter
}

# Send literal text WITHOUT pressing Enter (used to type multi-line content).
send_text() {
  tmux send-keys -t "$TMUX_SESSION" -l "$1"
}

# Look for any exit marker in the given text. Echoes the matched marker.
find_exit_marker() {
  local pane_text="$1"
  echo "$pane_text" | grep -oE "$EXIT_MARKER_RE" | tail -1
}

# Check if Claude is ready to receive input.
#
# Idle = (no busy indicators) AND (input prompt box "❯ ..." visible at bottom).
# Busy = "esc to interrupt" / "Running.../Thinking..." / "Compacting" /
#        "Enter to confirm" (any kind of confirmation prompt).
#
# Footer varies: "? for shortcuts" (default), "⏵⏵ bypass permissions on" (bypass mode),
# "⏵ accept edits on", etc. So we don't anchor on the footer text — we anchor on
# the input prompt glyph "❯" near the end of the pane.
claude_is_idle() {
  local pane="$1"
  local tail_30
  tail_30="$(echo "$pane" | awk 'NF' | tail -30)"

  # Busy / working indicators
  if echo "$tail_30" | grep -qiE 'esc to interrupt|Running\.\.\.|Thinking\.\.\.|\(esc to interrupt\)|tokens left|Compacting'; then
    return 1
  fi
  # Any confirmation prompt is open
  if echo "$tail_30" | grep -qE 'Enter to confirm.*Esc to cancel'; then
    return 1
  fi
  # Look for the input prompt glyph "❯" in the last 30 lines.
  # When idle, the line looks like:  ❯ Try "how do I log an error?"
  # or:  ❯ <empty>
  # When confirmations / Bash output are showing, "❯" won't be the lead glyph.
  if echo "$tail_30" | grep -qE '^[[:space:]]*❯[[:space:]]'; then
    return 0
  fi
  # Also accept "? for shortcuts" as a strong signal of idle
  if echo "$tail_30" | grep -qE '\?[[:space:]]+for shortcuts'; then
    return 0
  fi
  return 1
}

# -------- Phase 1: spawn tmux + launch claude --------
log "phase 1: spawning tmux session and launching claude"
# Use zsh because that's your login shell and has your env (PATH, RALPH_API_KEY etc.)
tmux new-session -d -s "$TMUX_SESSION" -x "$PANE_COLS" -y "$PANE_ROWS" -c "$WORKSPACE" zsh
sleep 1
session_exists || { err "failed to create tmux session"; exit 2; }

# Launch claude with permission bypass — Ralph is fully autonomous; we cannot
# afford interactive permission prompts blocking the loop. The runner relies on
# the ~/.claude/settings.json allow-list as the security boundary instead.
#
# --permission-mode bypassPermissions: don't prompt on tool calls.
# We also add the workspace explicitly so the runtime trust dialog is skipped
# whenever possible (still answered programmatically below as a safety net).
# Build the claude launch command. --chrome is opt-in (per-project config) — it
# requires the Claude for Chrome extension installed + signed in, plus your Mac
# to have a Chrome instance running. Without those, claude --chrome will print
# a friendly warning and proceed without browser access, which is fine.
claude_launch="claude --permission-mode bypassPermissions"
if [[ "$USE_CHROME" -eq 1 ]]; then
  claude_launch="$claude_launch --chrome"
  log "Claude for Chrome integration ENABLED (--chrome)"
fi
send_line "$claude_launch"
log "claude command sent: $claude_launch"

# -------- Phase 2: wait for trust prompt OR direct readiness --------
# Poll until we either see the trust prompt menu or the empty input prompt.
trust_handled=0
for attempt in $(seq 1 30); do
  sleep 1
  pane="$(capture_pane)"

  # Already idle (workspace previously trusted, claude logged in) — fast path
  if claude_is_idle "$pane"; then
    log "claude is idle (no trust prompt needed)"
    break
  fi

  # Trust prompt visible (default selection = "Yes, I trust this folder")?
  # We just press Enter — the safe default. (Number-shortcut "1" also works for
  # this specific prompt, but Enter alone is universally safe.)
  if echo "$pane" | grep -qE 'Yes, I trust this folder|I trust this'; then
    if [[ "$SKIP_TRUST" -eq 1 ]]; then
      err "trust prompt appeared but --skip-trust-prompt was set"
      exit 2
    fi
    log "trust prompt detected; pressing Enter (default = trust)"
    tmux send-keys -t "$TMUX_SESSION" Enter
    trust_handled=1
    sleep 3
    continue
  fi

  # Bypass-Permissions warning prompt (when using --permission-mode bypassPermissions)?
  # The cursor starts on "No, exit" (option 1). We need to press Down to move to
  # "Yes, I accept" (option 2), then Enter to confirm. Number keys would just
  # be typed into the prompt — Claude's menus use arrow-key navigation here.
  if echo "$pane" | grep -qE 'Bypass Permissions mode|Yes, I accept'; then
    log "bypass-permissions confirmation detected; sending Down + Enter"
    tmux send-keys -t "$TMUX_SESSION" Down
    sleep 0.2
    tmux send-keys -t "$TMUX_SESSION" Enter
    sleep 3
    continue
  fi

  # Login required? (would happen if not signed in to Max)
  if echo "$pane" | grep -qE 'Log in|/login|Press enter to authenticate'; then
    err "claude is not logged in — run 'claude' interactively once and log in"
    exit 2
  fi

  log "waiting for claude TUI to be ready (attempt $attempt/30)"
done

# After 30s of waiting, do a final readiness check.
pane="$(capture_pane)"
if ! claude_is_idle "$pane"; then
  err "claude TUI never became idle. Last 20 lines of pane:"
  echo "$pane" | tail -20 >&2
  exit 2
fi
log "claude TUI ready"

# -------- Phase 3: inject the prompt --------
# Sending a 200-line prompt via send-keys is fragile (tmux line buffering,
# special characters, etc). Instead, save prompt to a known location and
# ask claude to read it.
log "phase 3: injecting prompt by asking claude to read $PROMPT_FILE"

# Send a single-line instruction that points claude at the real prompt.
PROMPT_INSTRUCTION="Read the file at the absolute path: $PROMPT_FILE — then follow ALL of its instructions exactly. The prompt instructs you to print a RALPH_* exit marker at the very end of your final message; do not skip that step. Start now."

# tmux send-keys with -l (literal) preserves whitespace; then a separate Enter.
tmux send-keys -t "$TMUX_SESSION" -l "$PROMPT_INSTRUCTION"
tmux send-keys -t "$TMUX_SESSION" Enter
log "prompt instruction sent; entering watchdog loop"

# -------- Phase 4: watchdog loop --------
start_ts=$(date +%s)
last_change_ts=$start_ts
last_pane_hash=""
found_marker=""

while true; do
  sleep "$POLL_INTERVAL_SEC"
  now_ts=$(date +%s)
  elapsed=$((now_ts - start_ts))
  since_change=$((now_ts - last_change_ts))

  pane="$(capture_pane)"
  pane_hash="$(echo "$pane" | shasum | cut -c1-12)"

  if [[ "$pane_hash" != "$last_pane_hash" ]]; then
    last_pane_hash="$pane_hash"
    last_change_ts=$now_ts
    log "tick: elapsed=${elapsed}s, pane changed (hash $pane_hash)"
  else
    log "tick: elapsed=${elapsed}s, pane UNCHANGED for ${since_change}s"
  fi

  # Did the agent print one of our exit markers?
  marker="$(find_exit_marker "$pane" || true)"
  if [[ -n "$marker" ]]; then
    # Sanity: claude often re-shows the prompt instruction as input; make sure
    # the marker appears AFTER claude's own output, not just in our injected text.
    # We check that "find_exit_marker" sees the marker even after stripping
    # lines that look like the original instruction.
    cleaned="$(echo "$pane" | grep -v 'do not skip that step' | grep -v 'RALPH_ITER_OK)')"
    marker2="$(find_exit_marker "$cleaned" || true)"
    if [[ -n "$marker2" ]]; then
      found_marker="$marker2"
      log "exit marker detected: $found_marker"
      break
    fi
  fi

  # Idle timeout (pane unchanged for too long) = hang
  if [[ "$since_change" -ge "$IDLE_TIMEOUT_SEC" ]]; then
    err "idle timeout: pane unchanged for ${since_change}s (limit ${IDLE_TIMEOUT_SEC}s)"
    echo "$pane" | tail -30 >&2
    exit 124
  fi

  # Total timeout (regardless of activity)
  if [[ "$elapsed" -ge "$TOTAL_TIMEOUT_SEC" ]]; then
    err "total timeout: ${elapsed}s exceeds limit ${TOTAL_TIMEOUT_SEC}s"
    echo "$pane" | tail -30 >&2
    exit 124
  fi
done

# -------- Phase 5: dump final pane content to stdout --------
log "phase 5: emitting final pane content + clean shutdown"
# Print the marker so the bash driver can grep it (its contract).
echo "$found_marker"
echo ""
# And dump the trailing pane content as evidence (truncated to last 200 lines).
echo "$pane" | tail -200

# Politely tell claude to exit so it gets a chance to flush any state.
send_line "/exit"
sleep 1

exit 0
