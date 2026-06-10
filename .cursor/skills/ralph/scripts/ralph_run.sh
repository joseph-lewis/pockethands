#!/usr/bin/env bash
# ralph_run.sh — drive the Ralph loop.
#
# Usage:
#   ralph_run.sh [--project-root <path>] [--max-iter N | --unlimited] [--model M]
#                [--attended] [--foreground] [--dry-run]
#
# Defaults:
#   --project-root: nearest .ralph/ ancestor of PWD, else PWD.
#   --max-iter:     value of loop.default_max_iterations in config.json (100).
#   --unlimited:    run until tracker is fully complete (max 10000 iters,
#                   loop self-pauses on max_consecutive_failures = 5).
#   --model:        value of runner.model / loop.default_model (cp/claude-opus-4-7).
#   --attended:     prints each iteration's output live to terminal.
#   --foreground:   blocks until done (default is background via nohup).
#   --dry-run:      prints what it WOULD do, runs zero iterations.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
MAX_ITER=""
MODEL=""
ATTENDED=0
FOREGROUND=0
DRY_RUN=0
UNLIMITED=0
# Set when ralph_archive_and_advance.sh spawns us after a clean queue advance.
# Purely informational today (drives a clearer startup log line) but MUST be a
# recognised flag: the advance caller has passed it since 2026-06 and a missing
# case here makes `die "Unknown flag"` kill the spawned loop instantly, which
# surfaces downstream only as the opaque "queue-advance spawn produced no
# lock/log within 60s" failed_to_start — the exact auto-advance bug this guards
# against. Accept-and-forward future-proofs against the same class of mismatch.
FROM_QUEUE_ADVANCE=0
# --fresh: if the existing .ralph state is a STALE terminal hold (awaiting_human/
# stopped/paused) older than the staleness threshold, archive it and re-init from
# the same PRD before running, instead of resuming a days-old hold. See the
# STALE-STATE GUARD below.
FRESH=0
# Worktree resolution: when --worktree (or RALPH_WORKTREE=1) + --branch are
# given, ralph_run resolves PROJECT_ROOT to the isolated worktree dir for that
# branch instead of the main checkout. Lets you start a specific loop's worktree
# without manually typing its path. If exactly one ralph/* worktree exists for
# the project, --worktree alone (no --branch) auto-selects it.
# DEFAULT ON (2026-06-07) to match ralph_init.sh. If PROJECT_ROOT already points
# at a .ralph dir (the usual case), resolution is a no-op; otherwise we auto-
# select the single ralph worktree. Opt out with --no-worktree / RALPH_WORKTREE=0.
WORKTREE="${RALPH_WORKTREE:-1}"
WT_BRANCH=""
# Days after which a terminal-status .ralph counts as "stale". Override with
# RALPH_STALE_DAYS in the env. 3 days is conservative — an overnight run that
# legitimately paused this morning is NOT stale; a hold from last week is.
STALE_DAYS="${RALPH_STALE_DAYS:-3}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --max-iter|--max-iterations) MAX_ITER="$2"; shift 2 ;;
    --unlimited|--until-done) UNLIMITED=1; shift ;;
    --model) MODEL="$2"; shift 2 ;;
    --attended) ATTENDED=1; shift ;;
    --foreground) FOREGROUND=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --fresh) FRESH=1; shift ;;
    --worktree) WORKTREE=1; shift ;;
    --no-worktree) WORKTREE=0; shift ;;
    --branch) WT_BRANCH="$2"; shift 2 ;;
    --from-queue-advance) FROM_QUEUE_ADVANCE=1; shift ;;
    -h|--help) sed -n '2,18p' "${BASH_SOURCE[0]}"; exit 0 ;;
    # Forward-compat: an UNKNOWN flag must NOT kill a queue-advance-spawned loop.
    # Warn and ignore instead of die — a flag the advance caller adds in a newer
    # version should never silently break auto-advance on an older ralph_run.sh.
    --*) warn "Ignoring unknown flag: $1 (forward-compat — not fatal)"; shift ;;
    *) die "Unknown argument: $1" ;;
  esac
done

if [[ "$FROM_QUEUE_ADVANCE" -eq 1 ]]; then
  say "Started via queue auto-advance (--from-queue-advance)."
fi

# --unlimited = "run until tracker is fully [x] OR loop self-aborts on max consecutive failures".
# Implemented as a very high iteration cap (10000), which is effectively unbounded for any
# reasonable tracker (49 tasks * 10 iter avg << 10000).
if [[ "$UNLIMITED" -eq 1 ]]; then
  MAX_ITER=10000
fi

# ============================================================================
# WORKTREE RESOLUTION (2026-06-07)
# ----------------------------------------------------------------------------
# In worktree mode, this loop's .ralph lives inside its isolated worktree dir,
# NOT in the main checkout. Resolve PROJECT_ROOT to that worktree so all the
# logic below (which assumes PROJECT_ROOT contains .ralph) works unchanged.
#
# Resolution order:
#   1. If --project-root already points at a dir containing .ralph -> use it
#      (covers "ralph_run --project-root <worktree_path>", the path init prints).
#   2. Else if --worktree + --branch -> derive the worktree dir for that branch.
#   3. Else if --worktree alone and exactly one ralph/* worktree exists -> use it.
if [[ "${WORKTREE:-0}" == "1" ]] && type wt_ensure >/dev/null 2>&1; then
  _rr_base="${PROJECT_ROOT:-$PWD}"
  if [[ -n "$PROJECT_ROOT" && -d "$PROJECT_ROOT/.ralph" ]]; then
    : # already pointing at an initialized (worktree) root — nothing to do
  else
    _origin_repo="$(wt_resolve_origin_repo "$_rr_base")"
    if [[ -n "$WT_BRANCH" ]]; then
      _wt_path="$(wt_ensure "$_origin_repo" "$WT_BRANCH")" || die "Could not resolve worktree for branch '$WT_BRANCH'."
      [[ -n "$_wt_path" && -d "$_wt_path/.ralph" ]] || die "Worktree for '$WT_BRANCH' has no .ralph — run ralph_init.sh --worktree first."
      PROJECT_ROOT="$_wt_path"
      say "Worktree mode: resolved branch '$WT_BRANCH' -> $PROJECT_ROOT"
    else
      # Auto-select if exactly one ralph/* worktree exists.
      _wt_lines="$(wt_list "$_origin_repo" | grep -E '^ralph/' || true)"
      _wt_count="$(printf '%s\n' "$_wt_lines" | grep -c . || true)"
      if [[ "$_wt_count" == "1" ]]; then
        PROJECT_ROOT="$(printf '%s\n' "$_wt_lines" | head -1 | cut -f2)"
        say "Worktree mode: auto-selected the only ralph worktree -> $PROJECT_ROOT"
      elif [[ "$_wt_count" -gt 1 ]]; then
        warn "Multiple ralph worktrees exist — specify --branch <ralph/...>:"
        printf '%s\n' "$_wt_lines" | sed 's/^/    /' >&2
        die "Ambiguous worktree selection."
      fi
    fi
  fi
fi

PROJECT_ROOT="$(resolve_project_root "$PROJECT_ROOT")"
require_ralph_initialized "$PROJECT_ROOT"
cd "$PROJECT_ROOT"

CONFIG=".ralph/config.json"
STATE=".ralph/state.json"
TRACKER=".ralph/tracker.md"
STOP_FILE=".ralph/STOP"
LOG_DIR=".ralph/iterations"

# ============================================================================
# STALE-STATE GUARD (2026-06-04)
# ----------------------------------------------------------------------------
# Two failure modes this fixes (both observed on the WSL openhandapp install,
# whose .ralph sat at awaiting_human + a STOP sentinel for ~10 days):
#
#   (1) Leftover STOP sentinel. If a prior run left .ralph/STOP on disk, the
#       very first iter of _loop_inner.sh sees it and exits instantly — so a
#       user "starting" Ralph gets a silent no-op. We are EXPLICITLY starting
#       the loop now, so a stale STOP from a previous session is meaningless.
#       Clear it (loud log) before launch.
#
#   (2) Stale terminal hold. If state.status is a terminal hold
#       (awaiting_human / stopped / paused_max_failures / blocked) AND the last
#       iteration was > STALE_DAYS ago, resuming silently re-enters a days-old
#       blocker that may no longer be relevant. Default: WARN loudly and proceed
#       (the user asked to run). With --fresh: archive the stale .ralph and
#       re-init from the same PRD so the next run starts clean. Never auto-
#       destructive without --fresh.
#
# This runs BEFORE branch checks / preflight so the decision is made on the
# state as-found, and (for --fresh) re-init happens before we read branch/config.
# ============================================================================
if [[ -f "$STOP_FILE" ]]; then
  warn "Found a leftover STOP sentinel ($STOP_FILE) from a previous session — removing it before launch (we are explicitly starting now)."
  rm -f "$STOP_FILE"
fi

if [[ -f "$STATE" ]]; then
  _st_status="$(json_get "$STATE" status 2>/dev/null || echo '')"
  _st_last="$(json_get "$STATE" last_iter_at 2>/dev/null || echo '')"
  case "$_st_status" in
    awaiting_human|stopped|paused_max_failures|paused_oracle_failures|blocked|killed)
      # Compute age in days from last_iter_at (ISO-8601 UTC). Portable across
      # GNU date (Linux/WSL) and BSD date (macOS).
      _age_days=""
      if [[ -n "$_st_last" && "$_st_last" != "null" ]]; then
        _last_epoch="$(date -u -d "$_st_last" +%s 2>/dev/null || date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$_st_last" +%s 2>/dev/null || echo '')"
        if [[ -n "$_last_epoch" ]]; then
          _now_epoch="$(date -u +%s)"
          _age_days=$(( (_now_epoch - _last_epoch) / 86400 ))
        fi
      fi
      if [[ -n "$_age_days" && "$_age_days" -ge "$STALE_DAYS" ]]; then
        if [[ "$FRESH" -eq 1 ]]; then
          warn "STALE state: status='$_st_status', last iter ${_age_days}d ago (>= ${STALE_DAYS}d). --fresh given → archiving and re-initializing from the same PRD."
          _stale_prd="$(json_get "$STATE" running_prd_path 2>/dev/null || echo '')"
          # Mark completed=false → archive_and_advance refuses; so we archive by
          # hand via ralph_init's archive-before-clobber path: easiest is to set
          # status to a sentinel then call ralph_init with the same PRD, which
          # archives the existing .ralph (archive-loss-safe now) and scaffolds anew.
          if [[ -n "$_stale_prd" && "$_stale_prd" != "null" && -f "$_stale_prd" ]]; then
            say "Re-initializing fresh from: $_stale_prd"
            bash "$SCRIPT_DIR/ralph_init.sh" --project-root "$PROJECT_ROOT" --prd "$_stale_prd" --runner-kind "$(json_get "$CONFIG" runner.kind 2>/dev/null || echo claude-tmux)" || die "ralph_init --fresh re-init failed"
          else
            warn "Cannot --fresh re-init: running_prd_path missing or file gone ('$_stale_prd'). Proceeding with existing state instead."
          fi
        else
          warn "⚠️  STALE Ralph state detected: status='$_st_status', last iteration was ${_age_days} day(s) ago (threshold ${STALE_DAYS}d)."
          warn "    Resuming this loop will re-enter a stale hold that may no longer be relevant."
          warn "    Proceeding anyway (you explicitly ran ralph_run). To start clean instead, stop and re-run with:  --fresh"
        fi
      fi
      ;;
  esac
fi

# For the openhands-conversation runner: a "VARNAME='<jwt>'" fragment injected
# into the backgrounded loop's env whitelist so _loop_inner.sh / the OH runner
# can authenticate. Empty for every other runner kind. Populated in the
# openhands-conversation preflight branch below (the JWT is never logged).
OH_JWT_PASSTHROUGH=""

# Per-project secrets passthrough. The nohup background whitelist below does NOT
# inherit arbitrary env, so deploy secrets (e.g. AI2_PASS) set only in the
# launching shell get lost — every iter that shells out to a remote deploy then
# halts for credentials. Source ~/.config/ralph/<project>.env (chmod 600, never
# committed) and forward each exported var verbatim into the backgrounded loop.
# Values are single-quote-escaped so metacharacters survive; never echoed.
PROJECT_SECRETS_PASSTHROUGH=""
_proj_name="$(basename "$PROJECT_ROOT")"
_secret_file="$HOME/.config/ralph/${_proj_name}.env"
if [[ -f "$_secret_file" ]]; then
  # shellcheck disable=SC1090
  set -a; . "$_secret_file"; set +a
  # Forward only vars the file declares (parse VAR= lines, ignore comments).
  while IFS= read -r _vn; do
    [[ -z "$_vn" ]] && continue
    _vv="${!_vn:-}"
    [[ -z "$_vv" ]] && continue
    _ve="${_vv//\'/\'\\\'\'}"
    PROJECT_SECRETS_PASSTHROUGH+=" $_vn='$_ve'"
  done < <(grep -oE '^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=' "$_secret_file" | sed -E 's/^[[:space:]]*(export[[:space:]]+)?//; s/=$//' | sort -u)
fi

[[ -z "$MAX_ITER" ]] && MAX_ITER="$(json_get "$CONFIG" loop.default_max_iterations)"
[[ -z "$MODEL" ]] && MODEL="$(json_get "$CONFIG" loop.default_model)"
MAX_CONSECUTIVE_FAILURES="$(json_get "$CONFIG" loop.max_consecutive_failures)"
MIN_SECONDS="$(json_get "$CONFIG" loop.min_seconds_between_iters)"
BRANCH="$(json_get "$CONFIG" branch)"
PROJECT_NAME="$(json_get "$CONFIG" project_name)"

[[ "$MAX_ITER" =~ ^[0-9]+$ ]] || MAX_ITER=100
[[ "$MAX_CONSECUTIVE_FAILURES" =~ ^[0-9]+$ ]] || MAX_CONSECUTIVE_FAILURES=5
[[ "$MIN_SECONDS" =~ ^[0-9]+$ ]] || MIN_SECONDS=2

# Safety: hard cap. Bumped to 10000 to support --unlimited overnight runs.
# The REAL safety is `loop.max_consecutive_failures` (default 5) which pauses the loop
# if it's just thrashing — so an unbounded iter count is fine in practice.
if [[ "$MAX_ITER" -gt 10000 ]]; then
  warn "Capping --max-iter at 10000 (you asked for $MAX_ITER). Use --unlimited for typical runs."
  MAX_ITER=10000
fi

CURRENT_BRANCH="$(git branch --show-current)"
if [[ "$CURRENT_BRANCH" != ralph/* ]]; then
  die "Current branch is '$CURRENT_BRANCH' — must be a ralph/* branch. Run ralph_init.sh or checkout the ralph branch."
fi
if [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
  warn "Config branch is '$BRANCH' but current is '$CURRENT_BRANCH'. Using current."
fi

CURSOR_AGENT="$(find_cursor_agent)" || die "cursor-agent not found"

# --- Runner dispatch + per-runner preflight ---
RUNNER_KIND="$(json_get "$CONFIG" runner.kind)"
[[ -z "$RUNNER_KIND" || "$RUNNER_KIND" == "null" ]] && RUNNER_KIND="python"

if [[ "$RUNNER_KIND" == "python" ]]; then
  # Python runner needs an OpenAI-compatible API key.
  API_KEY_VAR="$(json_get "$CONFIG" runner.api_key_env)"
  [[ -z "$API_KEY_VAR" || "$API_KEY_VAR" == "null" ]] && API_KEY_VAR="RALPH_API_KEY"
  API_KEY_VAL="${!API_KEY_VAR:-}"
  if [[ -z "$API_KEY_VAL" ]]; then
    die "API key env var '$API_KEY_VAR' is empty. Add 'export $API_KEY_VAR=<key>' to ~/.zshenv and reopen your terminal, or pass it inline:  $API_KEY_VAR=<key> ralph_run.sh ..."
  fi
  export "$API_KEY_VAR"="$API_KEY_VAL"
elif [[ "$RUNNER_KIND" == "claude-tmux" ]]; then
  # Claude-tmux runner needs tmux + claude CLI + reachable required MCPs.
  command -v tmux >/dev/null || die "runner=claude-tmux but tmux not installed (run: brew install tmux)"
  command -v claude >/dev/null || die "runner=claude-tmux but claude CLI not installed (run: npm i -g @anthropic-ai/claude-code)"
  say "Runner is claude-tmux — running MCP preflight..."
  set +e
  bash "$SCRIPT_DIR/ralph_mcp_preflight.sh" --project-root "$PROJECT_ROOT"
  _pf_rc=$?
  set -e
  if [[ "$_pf_rc" -eq 3 ]]; then
    # AUTH wall: claude not logged in inside tmux (macOS Keychain/#10127, or a
    # lost login after an account logout). Do NOT die — that leaves the loop
    # thrashing every 60s under the watchdog. Park it in a watchdog-skippable
    # awaiting_human hold + fire ONE phone notification; the watchdog will
    # auto-re-arm once login is healthy again (see ralph_watchdog*.sh).
    warn "claude-tmux auth wall detected (preflight exit 3). Parking loop as awaiting_human + notifying."
    bash "$SCRIPT_DIR/ralph_hold.sh" --project-root "$PROJECT_ROOT" \
         --reason claude_auth \
         --note "claude is not logged in inside tmux — run: claude  then  /login (the loop auto-resumes once login is restored)" || true
    exit 3
  elif [[ "$_pf_rc" -ne 0 ]]; then
    die "MCP preflight failed (rc=$_pf_rc). See above. Fix the required MCPs and re-run."
  fi
  say "MCP preflight passed."
elif [[ "$RUNNER_KIND" == "openhands-conversation" ]]; then
  # OpenHands-conversation runner needs only curl + jq + the user's JWT.
  # Deliberately NO tmux check, NO claude-CLI check, NO Anthropic credentials —
  # the runner drives the user's OpenHands conversation over REST and works
  # with any LLM the user has an LlmProfile for (PRD §9.3). MCP preflight is
  # skipped: the user's MCP set lives in their per-user OpenHands settings,
  # managed server-side, not by this bash driver (PRD §9.4).
  command -v curl >/dev/null || die "runner=openhands-conversation but curl not installed"
  command -v jq   >/dev/null || die "runner=openhands-conversation but jq not installed"
  OH_JWT_ENV="$(json_get "$CONFIG" runner.openhands.jwt_env)"
  [[ -z "$OH_JWT_ENV" || "$OH_JWT_ENV" == "null" ]] && OH_JWT_ENV="RALPH_OH_JWT"
  if [[ -z "${!OH_JWT_ENV:-}" ]]; then
    die "runner=openhands-conversation but JWT env var '$OH_JWT_ENV' is empty. Export it (the user's OpenHands JWT) and re-run."
  fi
  # Build the env-passthrough fragment for the backgrounded loop (the nohup
  # whitelist does NOT inherit arbitrary env). Single-quote the value so a JWT
  # containing shell metacharacters is passed verbatim; escape any embedded
  # single quote. The JWT is NEVER echoed to the runner log.
  _oh_jwt_val="${!OH_JWT_ENV}"
  _oh_jwt_esc="${_oh_jwt_val//\'/\'\\\'\'}"
  OH_JWT_PASSTHROUGH="$OH_JWT_ENV='$_oh_jwt_esc'"
  # Liveness probe is advisory only — a down server is retried every 60s at
  # iter time via the RALPH_API_OFFLINE path, so don't fail the loop here.
  OH_BASE_URL="$(json_get "$CONFIG" runner.openhands.base_url)"
  if [[ -n "$OH_BASE_URL" && "$OH_BASE_URL" != "null" ]]; then
    if ! curl -sS -m 5 -o /dev/null -w '%{http_code}' "$OH_BASE_URL/api/health" 2>/dev/null | grep -q '^2'; then
      warn "OpenHands at $OH_BASE_URL did not answer /api/health — loop will retry every 60s on RALPH_API_OFFLINE."
    fi
  fi
  say "Runner is openhands-conversation — curl+jq present, $OH_JWT_ENV set."
else
  warn "Unknown runner.kind '$RUNNER_KIND'; defaulting to python at iter time."
fi

mkdir -p "$LOG_DIR"

# Dry-run: report and exit.
read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
total=$((unchecked + checked))

if [[ "$DRY_RUN" -eq 1 ]]; then
  cat <<EOF
[ralph dry-run]
  Project:        $PROJECT_NAME ($PROJECT_ROOT)
  Branch:         $CURRENT_BRANCH
  Stack:          $(json_get "$CONFIG" stack)
  Tests:          $(json_get "$CONFIG" commands.test)
  Lint:           $(json_get "$CONFIG" commands.lint)
  Model:          $MODEL
  Max iter:       $MAX_ITER
  Tasks:          $unchecked unchecked / $total total
  cursor-agent:   $CURSOR_AGENT
  Log dir:        $PROJECT_ROOT/$LOG_DIR
  Attended:       $ATTENDED
  Foreground:     $FOREGROUND

Would run loop now. No iterations executed.
EOF
  exit 0
fi

# Build the loop body prompt with config substitutions appended at the top.
LOOP_BODY_SRC="$RALPH_PROMPTS/loop_body.md"
[[ -f "$LOOP_BODY_SRC" ]] || die "Missing prompts/loop_body.md in skill"

# Unused helper retained for reference / manual single-iter runs.
# The real loop body lives in _loop_inner.sh (used by both fg and bg modes).
_unused_run_one_iter_legacy() {
  local iter_num="$1"
  local iter_dir="$LOG_DIR/iter-$(printf '%03d' "$iter_num")"
  mkdir -p "$iter_dir"

  local prompt_file="$iter_dir/prompt.md"
  local log_file="$iter_dir/agent.log"
  local exit_marker="$iter_dir/exit_marker.txt"

  {
    echo "# Ralph iteration $iter_num — $(ts_human)"
    echo "# Project: $PROJECT_NAME"
    echo "# Branch: $CURRENT_BRANCH"
    echo "# Iteration log dir: $iter_dir"
    echo ""
    cat "$LOOP_BODY_SRC"
  } > "$prompt_file"

  local model_args=()
  if [[ -n "$MODEL" && "$MODEL" != "auto" ]]; then
    model_args=(--model "$MODEL")
  fi

  local agent_cmd=("$CURSOR_AGENT" -p --force --approve-mcps "${model_args[@]}" --workspace "$PROJECT_ROOT")

  if [[ "$ATTENDED" -eq 1 ]]; then
    "${agent_cmd[@]}" "$(cat "$prompt_file")" 2>&1 | tee "$log_file"
  else
    "${agent_cmd[@]}" "$(cat "$prompt_file")" > "$log_file" 2>&1
  fi

  # Scan log for exit marker. Prefer the LAST occurrence.
  local marker
  marker="$(grep -oE 'RALPH_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED)' "$log_file" | tail -1 || true)"
  if [[ -z "$marker" ]]; then
    marker="RALPH_UNKNOWN"
  fi
  echo "$marker" > "$exit_marker"
  echo "$marker"
}

# ──────────────────────────────────────────────────────────────────────────────
# PER-RUN SCRIPT PIN (2026-06-10) — immutability against mid-run global edits.
# ──────────────────────────────────────────────────────────────────────────────
# Snapshot the whole scripts dir + prompts into this run's OWN .ralph/ at launch
# and exec from THAT frozen copy, so editing/rsyncing the global (or WSL host)
# scripts while a loop is live can't crash the running bash interpreter. Per-
# project (lives in this project's .ralph/), so parallel loops are unaffected.
# Fail-open: if the pin can't be written, fall back to the global dir.
PINNED_DIR=".ralph/bin"
PINNED_PROMPTS=".ralph/prompts"
_pin_ok=0
if mkdir -p "$PINNED_DIR" "$PINNED_PROMPTS" 2>/dev/null; then
  if cp -rf "$SCRIPT_DIR"/* "$PINNED_DIR"/ 2>/dev/null && [[ -f "$PINNED_DIR/_loop_inner.sh" ]]; then
    cp -rf "$RALPH_PROMPTS"/* "$PINNED_PROMPTS"/ 2>/dev/null || true
    _pin_ok=1
  fi
fi
if (( _pin_ok == 1 )); then
  EXEC_DIR="$PROJECT_ROOT/$PINNED_DIR"
  RALPH_PROMPTS="$PROJECT_ROOT/$PINNED_PROMPTS"
  say "Pinned loop scripts → $PINNED_DIR (immutable for this run)."
else
  EXEC_DIR="$SCRIPT_DIR"
  warn "Could not pin loop scripts to $PINNED_DIR — running from global skill dir."
fi

# Common env block both modes use.
export PROJECT_ROOT MAX_ITER MODEL MAX_CONSECUTIVE_FAILURES MIN_SECONDS
export CURRENT_BRANCH PROJECT_NAME CURSOR_AGENT LOG_DIR CONFIG STATE
export TRACKER STOP_FILE RALPH_PROMPTS

if [[ "$FOREGROUND" -eq 1 || "$ATTENDED" -eq 1 ]]; then
  say "Starting Ralph loop on $PROJECT_NAME ($CURRENT_BRANCH) [foreground]"
  say "Max iterations: $MAX_ITER  •  Model: $MODEL  •  Log dir: $LOG_DIR/"
  json_set "$STATE" "last_pid" "$$"
  bash "$EXEC_DIR/_loop_inner.sh"
else
  # Background via nohup.
  RUNNER_LOG="$LOG_DIR/runner.log"
  say "Backgrounding loop. Tail: tail -f $PROJECT_ROOT/$RUNNER_LOG"
  nohup bash -c "
    cd '$PROJECT_ROOT' && \
    source '$EXEC_DIR/_common.sh' && \
    PROJECT_ROOT='$PROJECT_ROOT' \
    MAX_ITER='$MAX_ITER' \
    MODEL='$MODEL' \
    MAX_CONSECUTIVE_FAILURES='$MAX_CONSECUTIVE_FAILURES' \
    MIN_SECONDS='$MIN_SECONDS' \
    CURRENT_BRANCH='$CURRENT_BRANCH' \
    PROJECT_NAME='$PROJECT_NAME' \
    CURSOR_AGENT='$CURSOR_AGENT' \
    LOG_DIR='$LOG_DIR' \
    CONFIG='$CONFIG' \
    STATE='$STATE' \
    TRACKER='$TRACKER' \
    STOP_FILE='$STOP_FILE' \
    ATTENDED=0 \
    RALPH_PROMPTS='$RALPH_PROMPTS' \
    $OH_JWT_PASSTHROUGH \
    $PROJECT_SECRETS_PASSTHROUGH \
    bash '$EXEC_DIR/_loop_inner.sh'
  " > "$RUNNER_LOG" 2>&1 &
  BG_PID=$!
  json_set "$STATE" "last_pid" "$BG_PID"
  say "Backgrounded as PID $BG_PID."
  say "  Status:  bash $SCRIPT_DIR/ralph_status.sh --project-root '$PROJECT_ROOT'"
  say "  Stop:    bash $SCRIPT_DIR/ralph_stop.sh --project-root '$PROJECT_ROOT'"
fi
