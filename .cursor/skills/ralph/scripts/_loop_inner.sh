#!/usr/bin/env bash
# _loop_inner.sh — the actual loop body, invoked by ralph_run.sh's background nohup
# (so it has all the env vars it needs without re-parsing flags).
#
# Required env: PROJECT_ROOT MAX_ITER MODEL MAX_CONSECUTIVE_FAILURES MIN_SECONDS
#               CURRENT_BRANCH PROJECT_NAME CURSOR_AGENT LOG_DIR CONFIG STATE
#               TRACKER STOP_FILE RALPH_PROMPTS

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

# ---------------------------------------------------------------------------
# Loop-level (cross-iteration) spiral detection — Oracle Prime PRD §4.6 (T6a).
#
# DETECTION ONLY. This task adds the rolling same-task hang/fail tracker and the
# "spiral declared" signal. The actual single-shot Prime RESCUE dispatch lands in
# T6b/T6b2 — so this code deliberately contains NO rescue dispatch (no profile
# switch, no PRIME_ITER_REASON), keeping the driver byte-for-byte pre-Prime when
# Prime is disabled (§4.7 master kill switch).
#
# Defined up here (before the env-var-dependent loop body) so the unit test can
# source this file with RALPH_LOOP_INNER_LIB=1 to exercise the pure functions
# without running the loop.

# resolve_loop_fail_limit: echo the effective loop-level threshold.
# oracle_prime.loop_fail_limit if a positive int; else fall back to the existing
# loop.same_task_hang_limit (zero-migration for pre-Prime configs); else 3.
resolve_loop_fail_limit() {
  local v
  v="$(json_get "$CONFIG" oracle_prime.loop_fail_limit)"
  if [[ "$v" =~ ^[0-9]+$ ]]; then echo "$v"; return 0; fi
  v="$(json_get "$CONFIG" loop.same_task_hang_limit)"
  if [[ "$v" =~ ^[0-9]+$ ]]; then echo "$v"; return 0; fi
  echo 3
}

# loop_prime_enabled: 0-exit iff oracle_prime.enabled is truthy (master kill
# switch). Note _common.sh's json_get prints Python's repr, so a JSON `true`
# arrives as "True" — accept the common truthy spellings.
loop_prime_enabled() {
  local v
  v="$(json_get "$CONFIG" oracle_prime.enabled)"
  case "$v" in true|True|TRUE|1) return 0 ;; *) return 1 ;; esac
}

# loop_spiral_track <outcome> <task_text> <limit>
# Rolling same-task hang/fail tracker with increment-AFTER-outcome semantics:
# the relevant counter is bumped, THEN checked against the limit — so with the
# default limit 3 a spiral is declared only after the 3rd consecutive same-task
# hang/fail finishes (the cheap Worker gets three genuine attempts first).
#   outcome   : hang | fail | ok | other
#   task_text : current first-unchecked tracker line (verbatim)
#   limit     : effective loop_fail_limit (already resolved w/ fallback)
# Shares state via globals so the driver and the unit test drive the same logic
# WITHOUT a subshell (a command-substitution call would lose the increments):
#   LOOP_SPIRAL_TASK LOOP_SPIRAL_HANG_COUNT LOOP_SPIRAL_FAIL_COUNT
# Counters reset when the bound task changes (a DIFFERENT task became
# first-unchecked, or the previous one was checked off → new line) or on an OK
# outcome (genuine progress). Sets LOOP_SPIRAL_DECLARED=1 and returns 0 iff a
# loop-level spiral is declared on THIS call; else clears it and returns 1.
loop_spiral_track() {
  local outcome="$1" task="$2" limit="$3"
  [[ "$limit" =~ ^[0-9]+$ ]] || limit=3
  LOOP_SPIRAL_DECLARED=0

  if [[ "$task" != "$LOOP_SPIRAL_TASK" ]]; then
    LOOP_SPIRAL_TASK="$task"
    LOOP_SPIRAL_HANG_COUNT=0
    LOOP_SPIRAL_FAIL_COUNT=0
  fi

  case "$outcome" in
    hang) LOOP_SPIRAL_HANG_COUNT=$((LOOP_SPIRAL_HANG_COUNT + 1)) ;;
    fail) LOOP_SPIRAL_FAIL_COUNT=$((LOOP_SPIRAL_FAIL_COUNT + 1)) ;;
    ok)   LOOP_SPIRAL_HANG_COUNT=0; LOOP_SPIRAL_FAIL_COUNT=0; return 1 ;;
    *)    : ;;  # 'other' (agent-raised question / blocked) — no increment, no reset
  esac

  if (( LOOP_SPIRAL_HANG_COUNT >= limit || LOOP_SPIRAL_FAIL_COUNT >= limit )); then
    LOOP_SPIRAL_DECLARED=1
    return 0
  fi
  return 1
}

# ---------------------------------------------------------------------------
# Loop-level Prime RESCUE dispatch — Oracle Prime PRD §4.6 / §4.7 (T6b).
#
# T6a (above) DECLARES the loop-level spiral (LOOP_SPIRAL_DECLARED). T6b CONSUMES
# that signal: on a declared spiral with Prime enabled + a resolved Prime profile,
# the driver dispatches a SINGLE-SHOT rescue — it re-runs the SAME iteration
# number with the Prime profile as the worker from round 1 (+ a prepended rescue
# briefing), recorded in PRIME_RESCUE_ATTEMPTED_FOR so it fires AT MOST ONCE per
# task. The one-shot PRIME_ITER_REASON is cleared at the top of every iteration's
# outcome dispatch so a NORMAL iter can never inherit it and run as Prime (§4.7.1).
# In-iter takeover detection is suppressed during the rescue (§4.7.2 — Prime is
# ALREADY the worker, so there is nothing to "take over" to).
#
# NOTE on ordering: the strict gate ordering vs auto-skip / hard-pause (the Prime
# gate must sit BEFORE auto-skip so a low same_task_hang_limit can't pre-empt
# Prime) is §4.6.1 / T6b2. T6b adds only the dispatch mechanism; it is fully
# enabled-gated (loop_prime_enabled) so a Prime-disabled run stays byte-for-byte
# pre-Prime (§4.4 / §4.7.4).

# resolve_prime_profile_name: echo the resolved Prime profile NAME from config
# (oracle_prime.profile_name — persisted by ralph_init per §4.5's
# prime→oracle→worker→active chain). Empty when null/blank → "no prime profile
# resolvable" → the rescue degrades to the pre-Prime path (§4.4 / §4.6).
resolve_prime_profile_name() {
  local v
  v="$(json_get "$CONFIG" oracle_prime.profile_name)"
  case "$v" in ""|null|None|NULL) echo "" ;; *) echo "$v" ;; esac
}

# loop_prime_profile_resolvable: 0-exit iff a non-empty Prime profile resolves.
loop_prime_profile_resolvable() {
  [[ -n "$(resolve_prime_profile_name)" ]]
}

# prime_rescue_attempted_has <task>: 0-exit iff a loop-level Prime rescue has
# ALREADY been dispatched for this exact task text (single-shot guard, §4.6.4 /
# §4.7.5 — no Prime-on-Prime spiral; one strong-model iteration per deadlock).
prime_rescue_attempted_has() {
  local task="$1" line
  while IFS= read -r line; do
    [[ "$line" == "$task" ]] && return 0
  done <<EOF
$PRIME_RESCUE_ATTEMPTED_FOR
EOF
  return 1
}

# prime_rescue_attempted_add <task>: record that Prime has rescued this task (so a
# second consecutive failure on the same task does NOT re-dispatch — it falls
# through to the normal auto-skip/oracle path).
prime_rescue_attempted_add() {
  local task="$1"
  prime_rescue_attempted_has "$task" && return 0
  if [[ -z "$PRIME_RESCUE_ATTEMPTED_FOR" ]]; then
    PRIME_RESCUE_ATTEMPTED_FOR="$task"
  else
    PRIME_RESCUE_ATTEMPTED_FOR="$PRIME_RESCUE_ATTEMPTED_FOR"$'\n'"$task"
  fi
}

# loop_prime_rescue_should_dispatch <task>: the loop-level rescue GATE (pure
# decision, no side effects). Return 0 (dispatch a single-shot Prime rescue) iff
# ALL hold:
#   - a loop-level spiral was declared this iter (LOOP_SPIRAL_DECLARED==1)
#   - Prime is enabled (master kill switch §4.7.4)
#   - a Prime profile resolves (§4.5)
#   - Prime has NOT already attempted THIS task (single-shot, §4.6.4)
# Any miss → return 1 → pre-Prime path (advisory / auto-skip / oracle).
loop_prime_rescue_should_dispatch() {
  local task="$1"
  [[ "${LOOP_SPIRAL_DECLARED:-0}" == "1" ]] || return 1
  loop_prime_enabled || return 1
  loop_prime_profile_resolvable || return 1
  prime_rescue_attempted_has "$task" && return 1
  return 0
}

# prime_clear_iter_reason: clear the one-shot rescue override (§4.7.1). Called at
# the TOP of every iteration's outcome dispatch so a NORMAL iteration can never
# inherit a stale PRIME_ITER_REASON and accidentally run under the Prime profile.
prime_clear_iter_reason() { PRIME_ITER_REASON=""; }

# prime_rescue_briefing <task> <reason>: echo the rescue briefing prepended to the
# rescue iteration's prompt (§4.6 step 2). Tells the stronger model it was called
# to break a LOOP-LEVEL spiral: diagnose the REAL blocker (often the whole
# approach/command, not a file edit), make the task GENUINELY pass, and append a
# durable guardrails.md lesson so the cheap worker won't re-spiral on the same thing.
prime_rescue_briefing() {
  local task="$1" reason="$2"
  cat <<EOF
# ⟳ ORACLE PRIME — LOOP-LEVEL RESCUE (you are a stronger model)

You are a stronger model called in to break a **loop-level spiral**. The cheap
worker has repeated the same approach on this task across multiple iterations and
it is almost certainly WRONG.

- Stuck task: ${task:-unknown}
- Why Prime was summoned: ${reason:-repeated same-task hang/fail across iterations}

Diagnose the REAL blocker — it may be the whole approach/command, not a file edit
(e.g. the project needs a different build tool entirely). Fix it so the task
GENUINELY passes its gates, and append a durable lesson to \`.ralph/guardrails.md\`
so the cheap worker does not re-spiral on the same thing. Then follow the normal
iteration instructions below.

---
EOF
}

# prime_apply_rescue_to_prompt <prompt_file> <task> <reason>: prepend the rescue
# briefing to an already-built per-iter prompt file (§4.6 step 2). One call per
# rescue iter.
prime_apply_rescue_to_prompt() {
  local prompt_file="$1" task="$2" reason="$3" tmp
  tmp="$(mktemp -t ralph-OpenHandApp-prime-rescue.XXXXXX)" || return 1
  { prime_rescue_briefing "$task" "$reason"; cat "$prompt_file"; } >"$tmp"
  mv "$tmp" "$prompt_file"
}

# prime_rescue_runner_env: echo the extra runner ENV (one VAR=VAL per line) for an
# iteration, derived from PRIME_ITER_REASON. During a rescue iter:
#   OH_RESCUE_PROFILE=<prime>  → the runner starts the conversation under the Prime
#                                profile from round 1 (§4.6 step 1).
#   OH_PRIME_ENABLED=false     → suppress IN-ITER takeover detection (§4.7.2 — no
#                                takeover-during-takeover; Prime is already worker).
# Emits NOTHING for a normal iter, so the worker invocation is byte-for-byte
# unchanged (no in-iter spiral flags passed) and the rescue carries no flag that
# would arm an in-iter takeover.
prime_rescue_runner_env() {
  [[ -n "${PRIME_ITER_REASON:-}" ]] || return 0
  printf 'OH_RESCUE_PROFILE=%s\n' "$(resolve_prime_profile_name)"
  printf 'OH_PRIME_ENABLED=%s\n'  "false"
}

# ---------------------------------------------------------------------------
# CRITICAL ordering — auto-skip / hard-pause must NOT pre-empt Prime
# (Oracle Prime PRD §4.6.1, T6b2).
#
# The driver's pre-existing "give up on a stuck task" paths (auto-skip on the hang
# path, oracle-auto-escalate + hard-pause on the fail path) are gated on thresholds
# (loop.same_task_hang_limit, MAX_CONSECUTIVE_FAILURES) that can be LOWER than
# oracle_prime.loop_fail_limit. If a give-up path fires first, the loop-level Prime
# rescue (which only fires at loop_fail_limit) NEVER gets its shot. §4.6.1 fixes the
# ordering so the order is always: N cheap-Worker attempts → 1 Prime rescue →
# (only if Prime ALSO fails) auto-skip/escalate. These are pure decision helpers so
# the unit test can exercise the ordering without running the loop body.

# resolve_same_task_hang_limit: echo the auto-skip hang threshold from config
# (loop.same_task_hang_limit if a positive int; else default 2). This is the
# pre-Prime "give up after N hangs on the same task" knob — left UNCHANGED in
# meaning; §4.6.1 only AND-guards it so it can't pre-empt Prime.
resolve_same_task_hang_limit() {
  local v
  v="$(json_get "$CONFIG" loop.same_task_hang_limit)"
  if [[ "$v" =~ ^[0-9]+$ ]]; then echo "$v"; return 0; fi
  echo 2
}

# prime_can_intervene <task>: 0-exit iff Prime is STILL able to rescue this exact
# task — i.e. Prime is enabled (master kill switch), a Prime profile resolves, AND
# Prime has NOT already attempted this task (single-shot). The inverse of "prime is
# disabled OR prime already tried this task" from §4.6.1.
prime_can_intervene() {
  local task="$1"
  loop_prime_enabled || return 1
  loop_prime_profile_resolvable || return 1
  prime_rescue_attempted_has "$task" && return 1
  return 0
}

# auto_skip_allowed <task>: 0-exit iff the auto-skip / give-up path is ALLOWED to
# fire — i.e. Prime can NOT intervene (disabled, no resolvable profile, OR already
# tried this task). This is the §4.6.1 guard ANDed into the existing auto-skip
# condition: auto-skip is SUPPRESSED until Prime has had its rescue attempt. When
# Prime is disabled this collapses to "always allowed" → the original pre-Prime
# auto-skip-at-same_task_hang_limit behaviour, byte-for-byte.
#   auto_skip_allowed = (prime_disabled OR prime_already_tried_this_task)
#                     = NOT prime_can_intervene
auto_skip_allowed() {
  local task="$1"
  prime_can_intervene "$task" && return 1
  return 0
}

# clamp_max_consecutive_failures <max> <fail_limit>: echo the effective hard-pause
# threshold (§4.6.1 (c)). The hard-pause threshold MUST stay ABOVE loop_fail_limit
# so the loop never pauses-on-failures before Prime gets its rescue. When Prime is
# ENABLED and max <= fail_limit, echo fail_limit+1 (clamped); otherwise echo max
# unchanged. PURE — the caller logs the warning when the value changes.
clamp_max_consecutive_failures() {
  local max="$1" fail_limit="$2"
  [[ "$max" =~ ^[0-9]+$ ]] || { echo "$max"; return 0; }
  [[ "$fail_limit" =~ ^[0-9]+$ ]] || { echo "$max"; return 0; }
  if loop_prime_enabled && (( max <= fail_limit )); then
    echo $(( fail_limit + 1 ))
  else
    echo "$max"
  fi
}

# loop_level_action <outcome> <task> <hang_limit> <fail_limit>: the SINGLE ordered
# loop-level gate (§4.6.1 (b)). Updates the rolling same-task tracker, then
# evaluates the give-up gates in the REQUIRED order — the loop-level Prime rescue
# gate FIRST, auto-skip ONLY after — and sets the LOOP_LEVEL_ACTION global to
# exactly one word:
#   prime_rescue : a loop-level spiral was declared AND Prime can still intervene
#                  (enabled + resolvable + not-yet-tried this task). The driver
#                  re-runs the SAME iter under the Prime profile.
#   auto_skip    : Prime can NOT intervene (disabled / no profile / already tried)
#                  AND the same-task HANG streak has reached same_task_hang_limit.
#                  Only reachable AFTER Prime has had its shot (or with Prime off,
#                  where it is the unchanged pre-Prime auto-skip).
#   none         : neither give-up gate fires this iter → the driver falls through
#                  to its normal per-marker handling (oracle / hard-pause etc).
# MUST be called DIRECTLY (never inside a command-substitution subshell) so the
# rolling LOOP_SPIRAL_* counter increments persist — read the result off the
# LOOP_LEVEL_ACTION global, exactly like loop_spiral_track / LOOP_SPIRAL_DECLARED.
loop_level_action() {
  local outcome="$1" task="$2" hang_limit="$3" fail_limit="$4"
  [[ "$hang_limit" =~ ^[0-9]+$ ]] || hang_limit=2
  [[ "$fail_limit" =~ ^[0-9]+$ ]] || fail_limit=3
  LOOP_LEVEL_ACTION=none

  # Update the rolling same-task hang/fail counters + the loop-level spiral signal
  # (T6a). Called directly so the increments land in the shared globals.
  loop_spiral_track "$outcome" "$task" "$fail_limit" || true

  # GATE 1 (FIRST — §4.6.1 (b)): loop-level Prime rescue. Sits BEFORE auto-skip so
  # a lower same_task_hang_limit can never pre-empt Prime.
  if loop_prime_rescue_should_dispatch "$task"; then
    LOOP_LEVEL_ACTION=prime_rescue
    return 0
  fi

  # GATE 2: auto-skip — only on the HANG path, only once the same-task hang streak
  # reaches same_task_hang_limit, AND only when auto-skip is allowed (Prime can't /
  # already-did intervene). The auto_skip_allowed guard is what keeps a low
  # same_task_hang_limit from firing before Prime at hang #2 (§4.6.1 (a)).
  if [[ "$outcome" == hang ]] \
     && (( LOOP_SPIRAL_HANG_COUNT >= hang_limit )) \
     && auto_skip_allowed "$task"; then
    LOOP_LEVEL_ACTION=auto_skip
    return 0
  fi

  return 0
}

# ---------------------------------------------------------------------------
# Model-failover plumbing — Oracle Prime PRD §4.8.2 Part C (T6c).
#
# Each tier (worker / oracle / Prime) carries its own `fallback_models` JSON
# array in config. The runner consumes a CSV via --fallback-models and uses it
# for the dead-pool-429 failover try-list (§4.8.2). The driver's job here is the
# JSON-array → CSV conversion and picking the RIGHT tier for the current iter.
# Pure functions, defined in the lib-seam region so the script test can source
# and assert them without spawning a runner.

# fallback_models_csv <config> <dotted.path>: read a JSON array at the given
# config path and echo its elements as a comma-joined CSV. Missing key, null,
# non-array, or empty array → echo "" (no flag value). Blank elements dropped.
fallback_models_csv() {
  local cfg="$1" path="$2"
  [[ -f "$cfg" ]] || { echo ""; return 0; }
  python3 -c "
import json, sys
try:
    data = json.load(open('$cfg'))
except Exception:
    print(''); sys.exit(0)
for k in '''$path'''.split('.'):
    if isinstance(data, dict):
        data = data.get(k)
    else:
        data = None
    if data is None:
        break
if isinstance(data, list):
    print(','.join(str(x).strip() for x in data if str(x).strip()))
else:
    print('')
" 2>/dev/null || echo ""
}

# iter_fallback_csv: the fallback CSV for THIS iteration's runner invocation.
# A loop-level Prime RESCUE iter (PRIME_ITER_REASON set) runs under the Prime
# profile, so it uses the oracle_prime tier's siblings; a normal worker iter
# uses the runner (Worker) tier's siblings. The oracle tier is plumbed
# separately where the oracle subprocess is spawned (§4.8.2 Part C).
iter_fallback_csv() {
  if [[ -n "${PRIME_ITER_REASON:-}" ]]; then
    fallback_models_csv "$CONFIG" oracle_prime.fallback_models
  else
    fallback_models_csv "$CONFIG" runner.fallback_models
  fi
}

# Library mode: source for the functions above WITHOUT running the loop body
# (used by tests/scripts/test_loop_spiral_detection.sh and
# tests/scripts/test_loop_prime_rescue.sh). Mirrors the RALPH_OH_RUNNER_LIB seam
# in ralph_runner_openhands.sh.
if [[ "${RALPH_LOOP_INNER_LIB:-0}" == "1" ]]; then
  return 0 2>/dev/null || exit 0
fi
# ---------------------------------------------------------------------------

cd "$PROJECT_ROOT"

LOOP_BODY_SRC="$RALPH_PROMPTS/loop_body.md"

# Runner config — dispatch between Python (OpenAI-compatible endpoint) and
# Claude (interactive in tmux with MCP access). runner.kind switches between
# them; the contract (prompt-file, exit markers, exit codes) is identical so
# the rest of this script doesn't care which one ran.
RUNNER_KIND="$(json_get "$CONFIG" runner.kind)"
[[ -z "$RUNNER_KIND" || "$RUNNER_KIND" == "null" ]] && RUNNER_KIND="python"

RUNNER_PY="$SCRIPT_DIR/ralph_runner.py"
RUNNER_CLAUDE="$SCRIPT_DIR/ralph_runner_claude.sh"
RUNNER_OH="$SCRIPT_DIR/ralph_runner_openhands.sh"

# Python-runner config (only relevant when RUNNER_KIND=python)
ENDPOINT="$(json_get "$CONFIG" runner.endpoint)"
[[ -z "$ENDPOINT" || "$ENDPOINT" == "null" ]] && ENDPOINT="https://localhost:20128/v1"
API_KEY_ENV_VAR="$(json_get "$CONFIG" runner.api_key_env)"
[[ -z "$API_KEY_ENV_VAR" || "$API_KEY_ENV_VAR" == "null" ]] && API_KEY_ENV_VAR="RALPH_API_KEY"
API_KEY="${!API_KEY_ENV_VAR:-}"
[[ -z "$API_KEY" ]] && API_KEY="${RALPH_API_KEY:-}"
if [[ "$RUNNER_KIND" == "python" && -z "$API_KEY" ]]; then
  warn "No API key found in env var '$API_KEY_ENV_VAR' or RALPH_API_KEY. Python iterations will fail."
fi
RUNNER_MAX_ROUNDS="$(json_get "$CONFIG" runner.max_rounds)"
[[ "$RUNNER_MAX_ROUNDS" =~ ^[0-9]+$ ]] || RUNNER_MAX_ROUNDS=60
RUNNER_MAX_TOKENS="$(json_get "$CONFIG" runner.max_tokens)"
[[ "$RUNNER_MAX_TOKENS" =~ ^[0-9]+$ ]] || RUNNER_MAX_TOKENS=8192

# Claude-tmux runner config (only relevant when RUNNER_KIND=claude-tmux)
CLAUDE_IDLE_TIMEOUT="$(json_get "$CONFIG" runner.claude_idle_timeout_sec)"
[[ "$CLAUDE_IDLE_TIMEOUT" =~ ^[0-9]+$ ]] || CLAUDE_IDLE_TIMEOUT=300
CLAUDE_TOTAL_TIMEOUT="$(json_get "$CONFIG" runner.claude_total_timeout_sec)"
[[ "$CLAUDE_TOTAL_TIMEOUT" =~ ^[0-9]+$ ]] || CLAUDE_TOTAL_TIMEOUT=1800
CLAUDE_PANE_SIZE="$(json_get "$CONFIG" runner.claude_pane_size)"
[[ -z "$CLAUDE_PANE_SIZE" || "$CLAUDE_PANE_SIZE" == "null" ]] && CLAUDE_PANE_SIZE="220x60"
# ON by default: pass --chrome to claude so Ralph always has the Claude for
# Chrome extension available (real browser with your logins/cookies/extensions).
# Claude itself decides whether to USE the browser per task — having the flag
# on just means "the capability is available if needed". If the extension isn't
# installed/signed in, claude prints a warning and proceeds without browser
# access (no crash). Opt out by setting runner.claude_use_chrome: false (e.g.
# for CI environments without Chrome).
CLAUDE_USE_CHROME_RAW="$(json_get "$CONFIG" runner.claude_use_chrome)"
case "$CLAUDE_USE_CHROME_RAW" in
  false|False|FALSE|0) CLAUDE_USE_CHROME=0 ;;
  *)                   CLAUDE_USE_CHROME=1 ;;   # default ON (includes null/missing/true)
esac

# OpenHands-conversation runner config (only relevant when
# RUNNER_KIND=openhands-conversation). Timeouts mirror the CLAUDE_* reads but
# come from the runner.openhands sub-block. This runner needs only curl + jq;
# it uses NO claude binary, NO tmux, and NO Anthropic credentials — it
# authenticates to the user's OpenHands server with the JWT named by
# runner.openhands.jwt_env.
OH_IDLE_TIMEOUT="$(json_get "$CONFIG" runner.openhands.idle_timeout_sec)"
[[ "$OH_IDLE_TIMEOUT" =~ ^[0-9]+$ ]] || OH_IDLE_TIMEOUT=300
OH_TOTAL_TIMEOUT="$(json_get "$CONFIG" runner.openhands.total_timeout_sec)"
[[ "$OH_TOTAL_TIMEOUT" =~ ^[0-9]+$ ]] || OH_TOTAL_TIMEOUT=1800

# Hang detection tunables (overridable via config).
# NOTE: these are initial defaults — the actual values used per-iter are
# re-read from config.json inside run_one_iter() so you can edit
# .ralph/config.json mid-loop and have the new values take effect on the
# very next iteration (no restart needed). See refresh_hang_tunables()
# below.
HANG_TIMEOUT_SEC=1800
HANG_STALL_SEC=300

# Re-read hang tunables from config (called at the start of each iter so
# .ralph/config.json edits are picked up live). Sets HANG_TIMEOUT_SEC and
# HANG_STALL_SEC globals.
refresh_hang_tunables() {
  local v
  v="$(json_get "$CONFIG" loop.hang_timeout_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_TIMEOUT_SEC="$v" || HANG_TIMEOUT_SEC=1800
  v="$(json_get "$CONFIG" loop.hang_stall_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_STALL_SEC="$v" || HANG_STALL_SEC=300
}
refresh_hang_tunables  # initial read at startup

# Default shell-timeout floor (T12). Read from loop.default_shell_timeout_sec
# (default 600 — the same 300→600 bump Homer made: long builds/installs need
# headroom so a timeout means "give it more time", not "the command is broken").
# Exported as RALPH_DEFAULT_SHELL_TIMEOUT_SEC into the runner environment so the
# worker model can apply it as the minimum timeout for any run_shell-equivalent
# call. The export propagates automatically to every runner child process spawned
# below (python / claude-tmux / openhands-conversation).
DEFAULT_SHELL_TIMEOUT_SEC="$(json_get "$CONFIG" loop.default_shell_timeout_sec)"
[[ "$DEFAULT_SHELL_TIMEOUT_SEC" =~ ^[0-9]+$ ]] || DEFAULT_SHELL_TIMEOUT_SEC=600
export RALPH_DEFAULT_SHELL_TIMEOUT_SEC="$DEFAULT_SHELL_TIMEOUT_SEC"

# Test/debug seam: if RALPH_PRINT_SHELL_TIMEOUT_AND_EXIT is set, print the
# resolved floor (and confirm the env export) then exit 0 BEFORE the loop body
# runs. Lets tests/scripts/test_shell_timeout.sh exercise the REAL resolution
# without spawning a runner. No effect in normal operation.
if [[ -n "${RALPH_PRINT_SHELL_TIMEOUT_AND_EXIT:-}" ]]; then
  echo "DEFAULT_SHELL_TIMEOUT_SEC=$DEFAULT_SHELL_TIMEOUT_SEC"
  echo "RALPH_DEFAULT_SHELL_TIMEOUT_SEC=$RALPH_DEFAULT_SHELL_TIMEOUT_SEC"
  exit 0
fi

# Smart hang-extension decision (T13). Pure helper for the hang watchdog: when
# an iter reaches its (possibly already-extended) total-time deadline, decide
# whether the iter is "slow but alive" (its log grew within the last
# HANG_STALL_SEC seconds → extend) or a "true stall" (log silent / no headroom
# left → kill). Kept as a standalone function so the watchdog loop stays
# readable AND so the test can exercise the extend-vs-kill logic directly
# (via the RALPH_TEST_WATCHDOG_DECISION seam below) without spawning a runner.
#
# Args (positional):
#   $1 idle  : seconds since the log last grew (now - last_change_time)
#   $2 stall : silence threshold (HANG_STALL_SEC)
#   $3 exts  : extensions already granted this iter (ITER_EXTENSIONS)
#   $4 max   : extension cap (2)
# Prints exactly one word:
#   "extend" — log grew within the last `stall` s AND we are under the cap.
#   "kill"   — log has been silent >= `stall` s, OR the extension cap is reached.
watchdog_timeout_decision() {
  local idle="$1" stall="$2" exts="$3" max="$4"
  if (( idle < stall )) && (( exts < max )); then
    echo "extend"
  else
    echo "kill"
  fi
}

# Test/debug seam (T13): exercise watchdog_timeout_decision without spawning a
# runner. When RALPH_TEST_WATCHDOG_DECISION is set, read the four inputs from
# env (WD_IDLE / WD_STALL / WD_EXTS / WD_MAX), print "extend" or "kill", and
# exit BEFORE the loop body runs. Used by tests/scripts/test_hang_extension.sh.
# No effect in normal operation.
if [[ -n "${RALPH_TEST_WATCHDOG_DECISION:-}" ]]; then
  watchdog_timeout_decision "${WD_IDLE:-0}" "${WD_STALL:-300}" "${WD_EXTS:-0}" "${WD_MAX:-2}"
  exit 0
fi

QUESTIONS_DIR=".ralph/questions"
mkdir -p "$QUESTIONS_DIR/pending" "$QUESTIONS_DIR/answered" "$QUESTIONS_DIR/resolved" "$QUESTIONS_DIR/logs"

# --------------------------------------------------------------------------
# Phase 7 push notify (PRD §3 / Gate 7) — fire ONE ralph loop-event push to the
# owning user's devices through the unified server-side PushDispatcher via
# `POST /api/v1/ralph/notify`. The endpoint derives the user from the JWT `sub`
# ONLY and 403s unless the caller owns `project_id`, so we just send the event +
# project id + a short free-text detail (the schema's `detail` is a STRING).
#
# Reuses the openhands-runner credential block exactly like
# ralph_answer_question.sh: base_url from config, JWT from $RALPH_OH_JWT (else
# config), project_id == the originating conversation id. This is BEST-EFFORT —
# a missing JWT/base_url/project_id, no curl, an unreachable server, or any
# non-2xx response is logged and ignored; a push NEVER breaks or stalls the
# loop. The JWT is NEVER echoed to the loop log (curl body is discarded).
RALPH_NOTIFY_BASE_URL="$(json_get "$CONFIG" runner.openhands.base_url)"
RALPH_NOTIFY_JWT="${RALPH_OH_JWT:-}"
if [[ -z "$RALPH_NOTIFY_JWT" || "$RALPH_NOTIFY_JWT" == "null" ]]; then
  RALPH_NOTIFY_JWT="$(json_get "$CONFIG" runner.openhands.jwt)"
fi
RALPH_NOTIFY_PROJECT_ID="$(json_get "$CONFIG" runner.openhands.conversation_id)"

# ralph_notify <event> [detail]
#   event  : ralph_question | ralph_halted | ralph_completed | ralph_advanced
#   detail : optional short free-text reason/summary (sent as a JSON string)
ralph_notify() {
  local event="$1"
  local detail="${2:-}"
  command -v curl >/dev/null 2>&1 || return 0
  if [[ -z "$RALPH_NOTIFY_BASE_URL" || "$RALPH_NOTIFY_BASE_URL" == "null" \
     || -z "$RALPH_NOTIFY_JWT" || "$RALPH_NOTIFY_JWT" == "null" \
     || -z "$RALPH_NOTIFY_PROJECT_ID" || "$RALPH_NOTIFY_PROJECT_ID" == "null" ]]; then
    say "push notify ($event): base_url/JWT/project_id not configured — no-op"
    return 0
  fi
  local payload
  payload="$(EVENT="$event" PID="$RALPH_NOTIFY_PROJECT_ID" DETAIL="$detail" python3 -c '
import json, os
body = {"event": os.environ["EVENT"], "project_id": os.environ["PID"]}
d = os.environ.get("DETAIL", "")
if d:
    body["detail"] = d
print(json.dumps(body))
' 2>/dev/null)"
  [[ -z "$payload" ]] && return 0
  local code
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 -X POST \
    "$RALPH_NOTIFY_BASE_URL/api/v1/ralph/notify" \
    -H "Authorization: Bearer $RALPH_NOTIFY_JWT" \
    -H 'Content-Type: application/json' \
    -d "$payload" 2>/dev/null || echo 000)"
  if [[ "$code" =~ ^2 ]]; then
    say "push notify ($event) -> HTTP $code"
  else
    warn "push notify ($event) -> HTTP $code (best-effort, ignored)"
  fi
  return 0
}

# Count pending (status=='pending', default) entries in queue.json — used at
# clean loop end to decide whether the queue advances to a NEXT PRD
# (ralph_advanced) on top of THIS PRD completing (ralph_completed). Mirrors the
# supervisor's queue_pending_count (_load_loop_state). Prints an integer.
ralph_queue_pending_count() {
  python3 -c '
import json, sys
try:
    q = json.load(open(".ralph/queue.json"))
    entries = q.get("entries", []) if isinstance(q, dict) else []
    print(sum(1 for e in entries if e.get("status", "pending") == "pending"))
except Exception:
    print(0)
' 2>/dev/null || echo 0
}

# Run one iteration with a watchdog. Sets globals:
#   ITER_MARKER (exit marker)
#   ITER_LOG (log file path)
#   ITER_HUNG (1 if watchdog killed it)
run_one_iter() {
  local iter_num="$1"
  local iter_dir="$LOG_DIR/iter-$(printf '%03d' "$iter_num")"
  mkdir -p "$iter_dir"
  local prompt_file="$iter_dir/prompt.md"
  ITER_LOG="$iter_dir/agent.log"
  ITER_HUNG=0
  ITER_EXTENSIONS=0   # T13: smart-extension counter, reset per iter (cap 2)

  # Re-read hang tunables from config — supports live-editing
  # .ralph/config.json mid-loop without a restart.
  refresh_hang_tunables

  {
    echo "# Ralph iteration $iter_num — $(ts_human)"
    echo "# Project: $PROJECT_NAME"
    echo "# Branch: $CURRENT_BRANCH"
    echo "# Iteration log dir: $iter_dir"
    echo ""
    cat "$LOOP_BODY_SRC"
  } > "$prompt_file"

  # Loop-level Prime RESCUE (§4.6 / §4.7, T6b). When the driver set the one-shot
  # PRIME_ITER_REASON for THIS iteration, it is a single-shot Prime rescue: prepend
  # the rescue briefing so the stronger model knows it is breaking a cross-iteration
  # spiral, and (for the openhands runner) start the conversation under the Prime
  # profile from round 1 with IN-ITER takeover detection suppressed (§4.7.2). The
  # rescue env comes from the single source of truth prime_rescue_runner_env(); it
  # is EMPTY for a normal iter so the worker invocation is byte-for-byte unchanged.
  local -a PRIME_ENV=()
  if [[ -n "${PRIME_ITER_REASON:-}" ]]; then
    local rescue_task _pl
    rescue_task="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
    prime_apply_rescue_to_prompt "$prompt_file" "$rescue_task" "$PRIME_ITER_REASON" || true
    while IFS= read -r _pl; do [[ -n "$_pl" ]] && PRIME_ENV+=( "$_pl" ); done < <(prime_rescue_runner_env)
    say "  ⟳ Oracle Prime RESCUE iter $iter_num under profile '$(resolve_prime_profile_name)' (in-iter detection suppressed): ${PRIME_ITER_REASON}"
  fi

  # Spawn the runner. Dispatch on runner.kind:
  #   - "python":     ralph_runner.py against OpenAI-compatible endpoint (9router/AI2)
  #   - "claude-tmux": ralph_runner_claude.sh driving Claude Code in tmux (full MCP access)
  : > "$ITER_LOG"

  # Model resolution priority: --model flag (MODEL env) → runner.model → loop.default_model → cp/claude-opus-4-7.
  local model_arg="$MODEL"
  if [[ -z "$model_arg" || "$model_arg" == "auto" ]]; then
    model_arg="$(json_get "$CONFIG" runner.model)"
  fi
  if [[ -z "$model_arg" || "$model_arg" == "null" ]]; then
    model_arg="$(json_get "$CONFIG" loop.default_model)"
  fi
  if [[ -z "$model_arg" || "$model_arg" == "null" || "$model_arg" == "auto" ]]; then
    model_arg="cp/claude-opus-4-7"
  fi

  # §4.8.2 Part C: per-tier dead-pool-429 failover siblings as CSV. Empty for
  # configs without fallback_models (pre-feature) → an empty --fallback-models
  # the runner treats as "no siblings", so this is byte-for-byte safe.
  local fallback_csv
  fallback_csv="$(iter_fallback_csv)"

  local agent_pid
  case "$RUNNER_KIND" in
    python)
      RALPH_API_KEY="$API_KEY" \
        python3 "$RUNNER_PY" \
          --prompt-file "$prompt_file" \
          --workspace "$PROJECT_ROOT" \
          --endpoint "$ENDPOINT" \
          --model "$model_arg" \
          --max-rounds "$RUNNER_MAX_ROUNDS" \
          --max-tokens "$RUNNER_MAX_TOKENS" \
          --fallback-models "$fallback_csv" \
          --verbose \
          > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
    claude-tmux)
      # Claude runner ignores --model (uses Claude Max sub directly via the CLI default).
      [[ -x "$RUNNER_CLAUDE" ]] || { warn "claude-tmux runner missing/non-exec: $RUNNER_CLAUDE"; ITER_HUNG=1; return; }
      chrome_flag=()
      [[ "$CLAUDE_USE_CHROME" -eq 1 ]] && chrome_flag=(--chrome)
      "$RUNNER_CLAUDE" \
        --prompt-file "$prompt_file" \
        --workspace "$PROJECT_ROOT" \
        --idle-timeout-sec "$CLAUDE_IDLE_TIMEOUT" \
        --total-timeout-sec "$CLAUDE_TOTAL_TIMEOUT" \
        --pane-size "$CLAUDE_PANE_SIZE" \
        "${chrome_flag[@]}" \
        --verbose \
        > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
    openhands-conversation)
      # OpenHands-conversation runner: drives the iter through the user's
      # per-user OpenHands conversation over curl + jq. No claude binary, no
      # tmux, no Anthropic credentials (the runner authenticates with the
      # JWT named by runner.openhands.jwt_env). Same prompt-file/marker/exit
      # contract as the other runners, so the watchdog below is unchanged.
      [[ -x "$RUNNER_OH" ]] || { warn "openhands-conversation runner missing/non-exec: $RUNNER_OH"; ITER_HUNG=1; return; }
      # PRIME_ENV is the loop-level Prime rescue env (§4.6, T6b) — empty for a
      # normal iter, so `env` runs the runner with no extra vars (a no-op).
      env ${PRIME_ENV[@]+"${PRIME_ENV[@]}"} "$RUNNER_OH" \
        --prompt-file "$prompt_file" \
        --workspace "$PROJECT_ROOT" \
        --idle-timeout-sec "$OH_IDLE_TIMEOUT" \
        --total-timeout-sec "$OH_TOTAL_TIMEOUT" \
        --verbose \
        > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
    *)
      warn "unknown runner.kind '$RUNNER_KIND' — defaulting to python"
      RALPH_API_KEY="$API_KEY" \
        python3 "$RUNNER_PY" \
          --prompt-file "$prompt_file" \
          --workspace "$PROJECT_ROOT" \
          --endpoint "$ENDPOINT" \
          --model "$model_arg" \
          --max-rounds "$RUNNER_MAX_ROUNDS" \
          --max-tokens "$RUNNER_MAX_TOKENS" \
          --fallback-models "$fallback_csv" \
          --verbose \
          > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
  esac
  echo "$agent_pid" > "$iter_dir/agent.pid"

  local start_time
  start_time=$(date +%s)
  local last_size=0
  local last_change_time=$start_time
  # T13: the deadline starts at HANG_TIMEOUT_SEC but can be pushed out by half
  # of HANG_TIMEOUT_SEC each time the iter proves it's still productive (see the
  # hard-cap block below). Max 2 extensions per iter (ITER_EXTENSIONS guard).
  local effective_timeout=$HANG_TIMEOUT_SEC

  while kill -0 "$agent_pid" 2>/dev/null; do
    sleep 5
    local now
    now=$(date +%s)
    local elapsed=$((now - start_time))

    # Hard total-time cap — with smart extension (T13). Reaching the deadline no
    # longer kills blindly: if the log grew within the last HANG_STALL_SEC
    # seconds the agent is slow-but-alive (e.g. a long Gradle/flutter build that
    # prints intermittently), so extend the deadline by half of HANG_TIMEOUT_SEC
    # rather than killing productive work. Capped at 2 extensions; once the log
    # goes truly silent (the stall path below) or the cap is hit, the kill path
    # fires exactly as before — the original hang-on-silence behaviour is
    # preserved unchanged.
    if (( elapsed > effective_timeout )); then
      local idle=$((now - last_change_time))
      if [[ "$(watchdog_timeout_decision "$idle" "$HANG_STALL_SEC" "$ITER_EXTENSIONS" 2)" == "extend" ]]; then
        ITER_EXTENSIONS=$((ITER_EXTENSIONS + 1))
        effective_timeout=$((effective_timeout + HANG_TIMEOUT_SEC / 2))
        say "Iter $iter_num reached timeout but log still growing (idle ${idle}s < ${HANG_STALL_SEC}s) — iter extended — still productive (extension ${ITER_EXTENSIONS}/2, new cap ${effective_timeout}s)"
      else
        warn "Iter $iter_num exceeded HANG_TIMEOUT_SEC=$HANG_TIMEOUT_SEC (effective ${effective_timeout}s, extensions ${ITER_EXTENSIONS}). Killing."
        kill -TERM "$agent_pid" 2>/dev/null || true
        sleep 2
        kill -KILL "$agent_pid" 2>/dev/null || true
        ITER_HUNG=1
        break
      fi
    fi

    # Log-stall detection.
    local cur_size
    cur_size=$(wc -c < "$ITER_LOG" 2>/dev/null | tr -d ' ' || echo 0)
    if [[ "$cur_size" -gt "$last_size" ]]; then
      last_size="$cur_size"
      last_change_time="$now"
    else
      local stall=$((now - last_change_time))
      if (( stall > HANG_STALL_SEC )); then
        # Check whether output looks like an interactive prompt ("?", "Choose", etc.) — heuristic.
        local tail_chunk
        tail_chunk="$(tail -c 4000 "$ITER_LOG" 2>/dev/null || true)"
        if echo "$tail_chunk" | grep -qiE '\?|please confirm|y/n|\(yes/no\)|choose one|which option'; then
          warn "Iter $iter_num appears to be waiting on a question (no log growth $stall s). Killing for oracle handoff."
        else
          warn "Iter $iter_num stalled $stall s with no log growth. Killing."
        fi
        kill -TERM "$agent_pid" 2>/dev/null || true
        sleep 2
        kill -KILL "$agent_pid" 2>/dev/null || true
        ITER_HUNG=1
        break
      fi
    fi
  done

  wait "$agent_pid" 2>/dev/null || true

  # Determine marker. Priority:
  #   1. Explicit marker in log.
  #   2. If hung: synthesize a question file and return RALPH_QUESTION.
  #   3. UNKNOWN otherwise.
  local marker
  marker="$(grep -oE 'RALPH_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)' "$ITER_LOG" | tail -1 || true)"

  if [[ -z "$marker" && "$ITER_HUNG" -eq 1 ]]; then
    # Synthesize a question file so the oracle can handle it.
    local q_file="$QUESTIONS_DIR/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter_num}-hung.md"
    local first_unchecked
    first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
    cat > "$q_file" <<EOF
---
iter: $iter_num
task: ${first_unchecked:-"(unknown — tracker was empty when hang detected)"}
asked_at: $(timestamp)
severity: blocking
synthesized_by: hang_detector
---
# Question

Iteration $iter_num hung (no log growth for $HANG_STALL_SEC s, or total runtime exceeded $HANG_TIMEOUT_SEC s) without producing an exit marker. The agent likely got stuck waiting on a clarification, an interactive prompt, or a deadlocked tool call.

## Context

Last 100 lines of agent.log are in: $ITER_LOG
Total log size at kill: $last_size bytes.

## Options I considered

1. Resume the SAME task with a stricter, more decisive prompt that forbids any waiting/clarification (recommended if the log shows the agent was making progress before stalling).
2. Skip to the NEXT tracker task and revisit this one later (recommended if the task seems blocked on something only a human can do).
3. Append a guardrail lesson "do not call <tool that hung> for this task type" and move on.

## My default guess (if forced)

Option 1 — restart the same task with a fresh context. Most hangs are recoverable.
EOF
    say "Hang detected; synthesized question file: $q_file"
    marker="RALPH_QUESTION"
  fi

  [[ -z "$marker" ]] && marker="RALPH_UNKNOWN"
  echo "$marker" > "$iter_dir/exit_marker.txt"
  ITER_MARKER="$marker"
}

json_set "$STATE" "status" "running"
json_set "$STATE" "stop_requested" "false"
# Ensure questions counter exists.
if [[ -z "$(json_get "$STATE" questions_raised)" || "$(json_get "$STATE" questions_raised)" == "null" ]]; then
  json_set "$STATE" "questions_raised" "0"
fi

consecutive_failures=0
iter=0

# Loop-level spiral tracker state (§4.6, T6a). Bound to the first-unchecked task
# text; reset when that task changes or is checked off. See loop_spiral_track().
LOOP_SPIRAL_TASK=""
LOOP_SPIRAL_HANG_COUNT=0
LOOP_SPIRAL_FAIL_COUNT=0
LOOP_SPIRAL_DECLARED=0

# Loop-level Prime RESCUE state (§4.6 / §4.7, T6b). PRIME_ITER_REASON is the
# one-shot rescue override (cleared at the top of every iter — §4.7.1);
# PRIME_RESCUE_ATTEMPTED_FOR is the single-shot-per-task guard (newline-delimited
# task texts — §4.6.4). Ephemeral per-loop state, never persisted across users.
PRIME_ITER_REASON=""
PRIME_RESCUE_ATTEMPTED_FOR=""

# Loop-level ordering decision (§4.6.1, T6b2). Set by loop_level_action() each
# iter to prime_rescue | auto_skip | none — the ordered give-up gate that keeps
# auto-skip / hard-pause from pre-empting the Prime rescue.
LOOP_LEVEL_ACTION=none

# §4.6.1 (c): keep the hard-pause threshold ABOVE loop_fail_limit when Prime is
# enabled, so the hard-pause (MAX_CONSECUTIVE_FAILURES) can NEVER swallow Prime's
# rescue turn. A misconfigured MAX_CONSECUTIVE_FAILURES <= loop_fail_limit is
# warned + clamped to loop_fail_limit + 1 for this run (config is never rewritten).
if loop_prime_enabled; then
  _lvl_fail_limit="$(resolve_loop_fail_limit)"
  _clamped_max="$(clamp_max_consecutive_failures "$MAX_CONSECUTIVE_FAILURES" "$_lvl_fail_limit")"
  if [[ "$_clamped_max" != "$MAX_CONSECUTIVE_FAILURES" ]]; then
    warn "Oracle Prime enabled but MAX_CONSECUTIVE_FAILURES=$MAX_CONSECUTIVE_FAILURES <= loop_fail_limit=$_lvl_fail_limit — clamping to $_clamped_max so the hard-pause can't pre-empt Prime (§4.6.1)."
    MAX_CONSECUTIVE_FAILURES="$_clamped_max"
  fi
  unset _lvl_fail_limit _clamped_max
fi

say "Background loop started (pid $$)"

while (( iter < MAX_ITER )); do
  iter=$((iter + 1))

  # §4.7.1: clear the one-shot Prime rescue override at the TOP of every
  # iteration's outcome dispatch so a NORMAL iter can never inherit a stale
  # PRIME_ITER_REASON and accidentally run under the Prime profile. The rescue
  # block below RE-sets it (transiently) only when it dispatches a rescue.
  prime_clear_iter_reason

  if [[ -f "$STOP_FILE" ]]; then
    say "STOP file detected. Exiting cleanly."
    json_set "$STATE" "status" "stopped"
    rm -f "$STOP_FILE"
    break
  fi

  read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
  if (( unchecked == 0 )); then
    say "All tracker tasks complete ($checked done). Exiting."
    json_set "$STATE" "status" "completed"
    json_set "$STATE" "completed_tasks" "$checked"
    break
  fi

  say "Iter $iter / $MAX_ITER — tasks: $unchecked unchecked, $checked done"
  json_set "$STATE" "current_iter" "$iter"
  json_set "$STATE" "last_iter_at" "\"$(timestamp)\""

  run_one_iter "$iter"
  json_set "$STATE" "total_iters_run" "$iter"

  # --- Loop-level ordered give-up gate (§4.6 / §4.6.1, T6a+T6b+T6b2) -------
  # Master kill switch (§4.7): the entire block is skipped when Prime is disabled,
  # so the driver behaves byte-for-byte as it did pre-Prime. When enabled,
  # loop_level_action() updates the rolling same-task tracker (T6a) and returns the
  # ORDERED decision (T6b2): the loop-level Prime rescue gate is evaluated FIRST,
  # auto-skip ONLY after — so a low same_task_hang_limit can never pre-empt Prime.
  LOOP_SPIRAL_DECLARED=0
  LOOP_LEVEL_ACTION=none
  if loop_prime_enabled; then
    lvl_task="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
    lvl_limit="$(resolve_loop_fail_limit)"
    lvl_hang_limit="$(resolve_same_task_hang_limit)"
    case "$ITER_MARKER" in
      RALPH_ITER_OK)   lvl_outcome=ok ;;
      RALPH_ITER_FAIL) lvl_outcome=fail ;;
      *)               [[ "$ITER_HUNG" -eq 1 ]] && lvl_outcome=hang || lvl_outcome=other ;;
    esac
    # Call DIRECTLY (NOT in a subshell) so the rolling counters + LOOP_LEVEL_ACTION
    # persist. Read the ordered decision off LOOP_LEVEL_ACTION below.
    loop_level_action "$lvl_outcome" "$lvl_task" "$lvl_hang_limit" "$lvl_limit"
    [[ "$LOOP_SPIRAL_DECLARED" == "1" ]] && \
      say "  ⟳ loop-level spiral declared on task: ${lvl_task:-unknown} (hang=$LOOP_SPIRAL_HANG_COUNT fail=$LOOP_SPIRAL_FAIL_COUNT limit=$lvl_limit)"

    # GATE 1 (FIRST): loop-level Prime RESCUE dispatch (§4.6 / §4.7, T6b). On a
    # single-shot-eligible rescue, set the one-shot PRIME_ITER_REASON, record the
    # task in PRIME_RESCUE_ATTEMPTED_FOR (so it fires AT MOST ONCE per task), and
    # RE-RUN the SAME iteration number under the Prime profile from round 1 (the
    # rescue briefing + Prime profile env are applied by run_one_iter via
    # PRIME_ITER_REASON). After the rescue, ITER_MARKER reflects the RESCUE outcome.
    # On Prime failure the single-shot guard prevents re-dispatch and the NEXT iter's
    # loop_level_action falls through to auto-skip (Prime can no longer intervene).
    if [[ "$LOOP_LEVEL_ACTION" == "prime_rescue" ]]; then
      prime_rescue_attempted_add "$lvl_task"
      PRIME_ITER_REASON="loop-level spiral on the same first-unchecked task across iterations (hang=$LOOP_SPIRAL_HANG_COUNT fail=$LOOP_SPIRAL_FAIL_COUNT, limit=${lvl_limit:-3}); the cheap worker's approach is almost certainly wrong"
      say "  ⟳ dispatching SINGLE-SHOT loop-level Prime rescue for: ${lvl_task:-unknown}"
      ralph_notify ralph_halted "iter $iter: loop-level spiral — dispatching Oracle Prime rescue for ${lvl_task:-unknown}"
      run_one_iter "$iter"   # re-run under Prime (PRIME_ITER_REASON consumed by run_one_iter)
      json_set "$STATE" "total_iters_run" "$iter"
      LOOP_SPIRAL_DECLARED=0  # signal consumed; re-evaluate fresh next iteration

    # GATE 2 (only AFTER Prime had its shot, §4.6.1): auto-skip the genuinely-stuck
    # task. Reached only when auto_skip_allowed (Prime disabled / no profile / already
    # tried) AND the same-task hang streak hit same_task_hang_limit. Flip the first
    # unchecked box to [x] with a note, append a FOLLOW-UP so the work isn't lost,
    # and reset the counters so the next iter starts on a fresh task.
    elif [[ "$LOOP_LEVEL_ACTION" == "auto_skip" ]]; then
      warn "  ⏭  iter $iter hung on the SAME task ${LOOP_SPIRAL_HANG_COUNT}× — auto-skipping (Oracle Prime already attempted it and could not unblock)."
      warn "     Task: ${lvl_task:-unknown}"
      ralph_notify ralph_halted "iter $iter: auto-skip after Prime rescue failed — ${lvl_task:-unknown}"
      skip_note="<!-- auto-skipped $(timestamp) after ${LOOP_SPIRAL_HANG_COUNT} same-task hangs (Oracle Prime rescue exhausted) — see .ralph/journal.md and FOLLOW-UP below -->"
      perl -i -pe '
        if (!$done && s/^(\s*-\s*)\[\s*\](\s+)(.+)$/$1\[x\]$2$3 '"$skip_note"'/) { $done = 1; }
      ' "$TRACKER" 2>/dev/null || true
      followup_text="- [ ] FOLLOW-UP (auto-added by Ralph $(date -u +%Y-%m-%d)): re-attempt task auto-skipped after ${LOOP_SPIRAL_HANG_COUNT} hangs + a Prime rescue. Original task: $(printf '%s' "$lvl_task" | sed 's/^[[:space:]]*-[[:space:]]*\[[[:space:]]*x\?[[:space:]]*\][[:space:]]*//')"
      awk -v note="$skip_note" -v insert="$followup_text" '
        { print } $0 ~ note && !ins { print insert; ins = 1 }
      ' "$TRACKER" > "$TRACKER.tmp" 2>/dev/null && mv "$TRACKER.tmp" "$TRACKER"
      {
        echo ""
        echo "## Auto-skip $(timestamp) — iter $iter"
        echo "After ${LOOP_SPIRAL_HANG_COUNT} same-task hangs AND an exhausted Oracle Prime rescue, the loop runner auto-skipped this task and added a FOLLOW-UP item. Task was:"
        echo ""
        echo "> ${lvl_task:-unknown}"
      } >> .ralph/journal.md 2>/dev/null || true
      LOOP_SPIRAL_TASK=""; LOOP_SPIRAL_HANG_COUNT=0; LOOP_SPIRAL_FAIL_COUNT=0; LOOP_SPIRAL_DECLARED=0
      consecutive_failures=0
      json_set "$STATE" "consecutive_failures" "0"
      read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
      json_set "$STATE" "completed_tasks" "$checked"
      say "    auto-skip done; advancing to next task. ($checked done / $((unchecked + checked)) total)"
      sleep "$MIN_SECONDS"
      continue
    fi
  fi

  case "$ITER_MARKER" in
    RALPH_ITER_OK)
      consecutive_failures=0
      json_set "$STATE" "consecutive_failures" "0"
      read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
      json_set "$STATE" "completed_tasks" "$checked"
      say "  ✓ iter $iter OK ($checked / $((unchecked + checked)) tasks done)"
      ;;
    RALPH_ITER_FAIL)
      consecutive_failures=$((consecutive_failures + 1))
      json_set "$STATE" "consecutive_failures" "$consecutive_failures"
      warn "  ✗ iter $iter FAILED ($consecutive_failures / $MAX_CONSECUTIVE_FAILURES)"
      # Autonomous-mode escalation: at 3 fails on the same task, ESCALATE to the oracle
      # by synthesizing a question. The oracle can then decide to skip the task, redesign,
      # or genuinely halt. This prevents thrashing on a single broken task overnight.
      if (( consecutive_failures == 3 )); then
        say "  ! 3 consecutive failures — synthesizing question for the oracle (auto-escalation)"
        synth_q_file=".ralph/questions/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter}-stuck.md"
        first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
        # Phase 7: the loop is stuck (3 fails in a row) — notify as halted.
        ralph_notify ralph_halted "iter $iter: 3 consecutive failures on task: ${first_unchecked:-unknown}"
        mkdir -p "$(dirname "$synth_q_file")"
        cat > "$synth_q_file" <<EOF
---
iter: $iter
task: ${first_unchecked:-"(unknown)"}
asked_at: $(timestamp)
severity: blocking
synthesized_by: consecutive_failures_escalation
---
# Question

The loop has now failed this task 3 iterations in a row. Each iter ran tests + lint and
something kept failing. The fresh-context agent could not self-correct from \`guardrails.md\`
alone. The recent guardrails lessons and journal entries show what was tried.

## Context

- Latest iter logs are in \`.ralph/iterations/iter-$(printf '%03d' $iter)/agent.log\`
- Most recent guardrail lessons are at the bottom of \`.ralph/guardrails.md\`
- Most recent journal entries are at the bottom of \`.ralph/journal.md\`

## Options I considered

1. **Reword the task** — split it into smaller, more verifiable sub-tasks.
2. **Skip the task** — flip its checkbox to \`[x]\` with a journal note that it was
   skipped due to repeated failures, and proceed to the next task.
3. **Halt the loop** — the task is too important to skip and we don't know how to
   make it pass. Wake the human.

## My default guess (if forced)

Option 1 (reword/split). Most stuck-task situations are caused by the task being
too broad for one iter — splitting almost always unblocks. Halt only if the task
is genuinely architectural and no PRD guidance applies.
EOF
        say "    auto-question written: $synth_q_file. Invoking oracle..."
        if bash "$SCRIPT_DIR/ralph_answer_question.sh" --project-root "$PROJECT_ROOT" >> "$LOG_DIR/runner.log" 2>&1; then
          say "    oracle answered the stuck-task question. Next iter will use the answer."
          consecutive_failures=0
          json_set "$STATE" "consecutive_failures" "0"
          qcount="$(json_get "$STATE" questions_raised)"
          [[ -z "$qcount" || "$qcount" == "null" ]] && qcount=0
          qcount=$((qcount + 1))
          json_set "$STATE" "questions_raised" "$qcount"
        else
          warn "    oracle could not resolve stuck-task. Continuing — may halt at $MAX_CONSECUTIVE_FAILURES."
        fi
      elif (( consecutive_failures >= MAX_CONSECUTIVE_FAILURES )); then
        warn "Max consecutive failures even after oracle escalation. Pausing."
        json_set "$STATE" "status" "paused_max_failures"
        break
      fi
      ;;
    RALPH_QUESTION)
      # Increment questions counter, run the oracle, then continue the loop.
      qcount="$(json_get "$STATE" questions_raised)"
      [[ -z "$qcount" || "$qcount" == "null" ]] && qcount=0
      qcount=$((qcount + 1))
      json_set "$STATE" "questions_raised" "$qcount"

      # User-blocking detector: if the agent flagged the freshest pending
      # question with `severity: user_blocking` (or the question synthesized
      # in the BLOCKED handler did so), halt the loop instead of asking the
      # oracle. The oracle has no useful answer when a human action is
      # required — looping just burns iters until the human shows up.
      newest_pending_q="$(ls -1t .ralph/questions/pending/Q-*.md 2>/dev/null | head -1 || true)"
      if [[ -n "$newest_pending_q" ]] \
         && grep -qE '^severity:[[:space:]]*user[_-]blocking' "$newest_pending_q"; then
        warn "  ⏸ iter $iter raised a USER-BLOCKING question. Halting loop."
        warn "     Question: $newest_pending_q"
        warn "     Resolve the blocker, then restart with: bash ~/.cursor/skills/ralph/scripts/ralph_run.sh --unlimited"
        json_set "$STATE" "status" "awaiting_human"
        json_set "$STATE" "blocked_on_question" "\"$newest_pending_q\""
        # Phase 7: a user-blocking question halts the loop — notify as halted.
        ralph_notify ralph_halted "iter $iter raised a user-blocking question; loop halted awaiting human"
        break
      fi

      # Phase 7: a pending question was written (RALPH_QUESTION). Notify the
      # owning user before the oracle attempts a resolution.
      ralph_notify ralph_question "iter $iter raised a question"

      say "  ? iter $iter raised a question. Invoking oracle..."
      # Run the oracle. Failure here is non-fatal — we still continue (with a warn).
      if bash "$SCRIPT_DIR/ralph_answer_question.sh" --project-root "$PROJECT_ROOT" >> "$LOG_DIR/runner.log" 2>&1; then
        say "    oracle answered. Next iter will read the answer."
        # Reset consecutive_failures: a question is not a failure.
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"
      else
        warn "    oracle returned non-zero. Question stays pending. Treating as failure."
        consecutive_failures=$((consecutive_failures + 1))
        json_set "$STATE" "consecutive_failures" "$consecutive_failures"
        if (( consecutive_failures >= MAX_CONSECUTIVE_FAILURES )); then
          warn "Max consecutive failures (oracle errors). Pausing."
          json_set "$STATE" "status" "paused_oracle_failures"
          break
        fi
      fi
      ;;
    RALPH_ALL_DONE)
      say "  ✓ iter $iter reports ALL DONE"
      json_set "$STATE" "status" "completed"
      break
      ;;
    RALPH_WRONG_BRANCH)
      warn "Iter $iter reports wrong branch. Aborting."
      json_set "$STATE" "status" "aborted_wrong_branch"
      break
      ;;
    RALPH_BLOCKED)
      # Convert BLOCKED into a question — oracle decides whether to skip the task or halt.
      # EXCEPTION: if the first unchecked task is marked "User-blocking" in the tracker,
      # we know up front no oracle answer can unblock it — halt and wait for a human.
      first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
      # Phase 7: the iter reported BLOCKED — notify as halted (the loop either
      # halts for a human or escalates to the oracle; either way the user wants
      # to know the loop hit a blocker).
      ralph_notify ralph_halted "iter $iter reported BLOCKED on task: ${first_unchecked:-unknown}"
      if [[ "$first_unchecked" == *"User-blocking"* ]] \
         || [[ "$first_unchecked" == *"user-blocking"* ]] \
         || [[ "$first_unchecked" == *"USER-BLOCKING"* ]]; then
        warn "  ⏸ iter $iter reports BLOCKED on a user-blocking task. Halting loop."
        warn "     Task: $first_unchecked"
        warn "     Resolve the blocker, then restart with: bash ~/.cursor/skills/ralph/scripts/ralph_run.sh --unlimited"
        json_set "$STATE" "status" "awaiting_human"
        json_set "$STATE" "blocked_on_task" "\"$(printf '%s' "$first_unchecked" | head -c 200 | sed 's/"/\\"/g')\""
        break
      fi
      warn "Iter $iter reports BLOCKED. Synthesizing oracle question instead of halting."
      synth_q_file=".ralph/questions/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter}-blocked.md"
      mkdir -p "$(dirname "$synth_q_file")"
      cat > "$synth_q_file" <<EOF
---
iter: $iter
task: ${first_unchecked:-"(unknown)"}
asked_at: $(timestamp)
severity: blocking
synthesized_by: ralph_blocked_marker
---
# Question

Iter $iter exited \`RALPH_BLOCKED\` — the agent decided this task is genuinely unstartable
from inside the loop's sandbox (e.g. needs external infra, credentials, manual ops). It
left a journal entry explaining why.

## Context

- Iter log: \`.ralph/iterations/iter-$(printf '%03d' $iter)/agent.log\`
- Latest journal entries at the bottom of \`.ralph/journal.md\`

## Options I considered

1. **Skip the blocked task** — flip its checkbox to \`[x]\` with a journal note that it
   requires external action; the human will handle it during morning review. Loop proceeds.
2. **Halt the loop** — wake the human now.

## My default guess (if forced)

Option 1 (skip + flip). Per the M1 precedent, infrastructure tasks should not block
the Flutter loop. Only halt if NO subsequent task can make progress without this one.
EOF
      say "    auto-question written. Invoking oracle..."
      if bash "$SCRIPT_DIR/ralph_answer_question.sh" --project-root "$PROJECT_ROOT" >> "$LOG_DIR/runner.log" 2>&1; then
        say "    oracle answered the BLOCKED escalation. Loop continues."
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"
        qcount="$(json_get "$STATE" questions_raised)"
        [[ -z "$qcount" || "$qcount" == "null" ]] && qcount=0
        qcount=$((qcount + 1))
        json_set "$STATE" "questions_raised" "$qcount"
      else
        warn "    oracle failed to resolve BLOCKED. Halting."
        json_set "$STATE" "status" "blocked"
        break
      fi
      ;;
    *)
      consecutive_failures=$((consecutive_failures + 1))
      json_set "$STATE" "consecutive_failures" "$consecutive_failures"
      warn "  ? iter $iter had no clean exit marker (got: $ITER_MARKER)."
      if (( consecutive_failures >= MAX_CONSECUTIVE_FAILURES )); then
        warn "Max consecutive failures (unknown markers). Pausing."
        json_set "$STATE" "status" "paused_max_failures"
        break
      fi
      ;;
  esac

  sleep "$MIN_SECONDS"
done

read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
json_set "$STATE" "completed_tasks" "$checked"
final_status="$(json_get "$STATE" "status")"
if [[ "$final_status" == "running" ]]; then
  json_set "$STATE" "status" "finished"
fi
say "Loop finished. Status: $final_status. Tasks: $checked / $((unchecked + checked)). Iters run: $iter. Questions raised: $(json_get "$STATE" questions_raised)."

# Phase 7: clean loop-end notifications + queue advance.
# Only fires when the tracker is genuinely complete (no unchecked boxes) —
# a MAX_ITER / paused / aborted exit does NOT trigger this.
if (( unchecked == 0 )) && [[ "$final_status" == "completed" || "$final_status" == "finished" ]]; then
  ralph_notify ralph_completed "all $checked tasks complete"

  # Real queue-advance: call ralph_archive_and_advance.sh which:
  #   1. Marks current queue entry "completed" in queue.json
  #   2. Archives .ralph/ to .ralph-<slug>/
  #   3. Initialises the next PRD's .ralph/ from the queue
  #   4. Spawns a fresh ralph_run.sh via double-fork (survives parent death)
  # Without this call, the notification fires but nothing actually advances.
  ADVANCE_SCRIPT="$SCRIPT_DIR/ralph_archive_and_advance.sh"
  if [[ -x "$ADVANCE_SCRIPT" ]]; then
    queue_pending="$(ralph_queue_pending_count)"
    if [[ "$queue_pending" =~ ^[0-9]+$ ]] && (( queue_pending > 0 )); then
      say "Queue has $queue_pending pending PRD(s) — calling archive_and_advance..."
      # Run synchronously so we can capture its exit code. It double-forks
      # the new ralph_run.sh internally, so it returns quickly (~5s).
      if bash "$ADVANCE_SCRIPT" --project-root "$PROJECT_ROOT"; then
        ralph_notify ralph_advanced "queue advancing — $queue_pending PRD(s) remaining"
        say "Queue advance succeeded. New loop spawned."
      else
        say "WARNING: ralph_archive_and_advance.sh exited non-zero (code $?). Queue may not have advanced." >&2
        say "  Inspect: $PROJECT_ROOT/.ralph/iterations/queue-advance-spawn.log" >&2
      fi
    else
      say "Queue empty — no advance needed."
    fi
  else
    # Script missing — emit the old-style notification only (degraded mode).
    say "WARNING: $ADVANCE_SCRIPT not found — queue advance skipped (notification only)." >&2
    queue_pending="$(ralph_queue_pending_count)"
    if [[ "$queue_pending" =~ ^[0-9]+$ ]] && (( queue_pending > 0 )); then
      ralph_notify ralph_advanced "queue advancing — $queue_pending PRD(s) remaining (MANUAL ADVANCE REQUIRED)"
    fi
  fi
fi
