#!/usr/bin/env bash
# _loop_inner.sh — the actual loop body, invoked by ${PFX}_run.sh's background nohup
# (so it has all the env vars it needs without re-parsing flags).
#
# Required env: PROJECT_ROOT MAX_ITER MODEL MAX_CONSECUTIVE_FAILURES MIN_SECONDS
#               CURRENT_BRANCH PROJECT_NAME CURSOR_AGENT LOG_DIR CONFIG STATE
#               TRACKER STOP_FILE HOMER_PROMPTS

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

# CRITICAL (2026-05-22 fix): _common.sh does `set -euo pipefail` (line 4) which
# enables errexit IN THIS SHELL after sourcing. We do NOT want errexit in the
# driver loop — non-zero from grep/json/etc. inside the loop must not silently
# kill the driver (the loop has its own consecutive_failures + iter_safe_body
# protections). Without this re-disable, a fresh-init loop (no iter-NNN dirs
# yet) dies at line ~487's failing grep | sort | tail pipeline + pipefail +
# errexit, with zero output and no logs — exactly the silent death that broke
# the queue auto-advance path on 2026-05-22.
set +e

cd "$PROJECT_ROOT"

# ──────────────────────────────────────────────────────────────────────────────
# UNIFIED SINGLE-SOURCE LOOP (2026-06-03) — ralph + homer + autopilot share THIS
# exact file. The only thing that differs per install is the skill-folder name,
# from which we auto-detect a prefix (PFX). Everything else — markers, sibling
# script names, the prompt-dir env var, auto-commit identity, restart hints — is
# derived from PFX so the file is byte-identical in homer/, ralph/ (mac proj +
# global) and the WSL bin. Behaviour is selected ONLY by the project's own
# config.json: each tool sets just the keys it uses; the other tool's blocks are
# inert no-ops (e.g. a Ralph config has no oracle_prime.* → Prime stays off; a
# Homer config has no runner.openhands.* → push-notify stays a silent no-op).
# ──────────────────────────────────────────────────────────────────────────────
case "$SCRIPT_DIR" in
  */homer/scripts|*/homer)        PFX="homer"; PFX_UC="HOMER" ;;
  */ralph/scripts|*/ralph)        PFX="ralph"; PFX_UC="RALPH" ;;
  */openhands-ralph/bin|*/openhands-ralph/*) PFX="ralph"; PFX_UC="RALPH" ;;  # WSL/AutoPilot install
  *)                              PFX="ralph"; PFX_UC="RALPH" ;;  # safe default: ralph
esac
# Prompt dir is exported by <pfx>_run.sh as RALPH_PROMPTS or HOMER_PROMPTS.
_prompts_var="${PFX_UC}_PROMPTS"
PROMPTS_DIR="${!_prompts_var:-}"
_apikey_var="${PFX_UC}_API_KEY"   # bare-fallback env var name for the runner key
if [[ -z "$PROMPTS_DIR" ]]; then
  # Fallback: prompts live next to this script's skill folder.
  PROMPTS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/prompts"
fi

# ──────────────────────────────────────────────────────────────────────────────
# Push notifications (push_notify) — phone push for lifecycle events. Best-effort
# POST to the OpenHands /api/v1/ralph/notify endpoint with the project id + a
# short free-text detail. Credentials come from runner.openhands.* (base_url,
# jwt / $<PFX_UC>_OH_JWT, conversation_id). A missing JWT/base_url/project_id, no
# curl, an unreachable server, or any non-2xx is logged and ignored — a push
# NEVER breaks or stalls the loop. The JWT is NEVER echoed (curl body discarded).
# Homer configs have no runner.openhands.* block, so this is a silent no-op there.
_ohjwt_var="${PFX_UC}_OH_JWT"
NOTIFY_BASE_URL="$(json_get "$CONFIG" runner.openhands.base_url)"
NOTIFY_JWT="${!_ohjwt_var:-}"
if [[ -z "$NOTIFY_JWT" || "$NOTIFY_JWT" == "null" ]]; then
  NOTIFY_JWT="$(json_get "$CONFIG" runner.openhands.jwt)"
fi
NOTIFY_PROJECT_ID="$(json_get "$CONFIG" runner.openhands.conversation_id)"

# Notifier binary for the LOCAL fallback path (when there is no OpenHands
# binding to POST /ralph/notify). Overridable for tests. Default: gocode-notify.
NOTIFY_CLI_BIN="${RALPH_NOTIFY_BIN:-gocode-notify}"

# push_notify_local <event> [detail]
#   Local-loop fallback used when runner.openhands.* is NOT configured (a
#   purely-local Ralph/Homer loop with no server conversation behind it). Routes
#   the lifecycle event through the gocode-notify CLI's loop kinds so the phone
#   still gets a push — and, crucially, one that is badged "Autopilot" (the
#   server auto-stamps autopilot=true for loop_completed/loop_halted, so a local
#   loop is visually DISTINCT from a normal chat-finished push). Best-effort:
#   missing CLI / slow send can never block or fail the loop. Accuracy: only
#   real loop lifecycle events reach here (a normal chat never calls push_notify),
#   so this can never mislabel a hand-driven chat.
push_notify_local() {
  local event="$1"
  local detail="${2:-}"
  command -v "$NOTIFY_CLI_BIN" >/dev/null 2>&1 || return 0
  # Map the ralph lifecycle event → a CLI loop kind + tray title. Only terminal
  # / needs-you events get a push locally; purely-informational ones (advanced)
  # are skipped to avoid noise.
  local kind title
  case "$event" in
    ralph_completed) kind="loop_completed"; title="Autopilot finished" ;;
    ralph_halted)    kind="loop_halted";    title="Autopilot paused — needs you" ;;
    # ralph_question is intentionally NOT pushed: an oracle-answerable question
    # is auto-resolved with no human action, so it must stay silent. A question
    # the human truly has to answer is re-emitted as ralph_halted (which DOES
    # push) from the user-blocking branch. Mapping it to loop_halted here was the
    # bug that pushed "Autopilot has a question" for every oracle-answerable Q.
    ralph_question)  return 0 ;;
    ralph_waiting)   kind="loop_halted";    title="Autopilot waiting (will auto-resume)" ;;
    *)               return 0 ;;  # ralph_advanced + anything else: no local push
  esac
  local body_text="${detail:-Autopilot loop update for ${PROJECT_NAME}.}"
  # --source ${PFX} ("ralph"/"homer") gives the tray its origin label; the
  # server adds the "· Autopilot" badge off the loop kind. Fire-and-forget.
  "$NOTIFY_CLI_BIN" send \
    --kind "$kind" \
    --source "$PFX" \
    --project "$PROJECT_NAME" \
    --title "$title" \
    --body "$body_text" >/dev/null 2>&1 || true
  say "push notify local ($event -> $kind) via $NOTIFY_CLI_BIN"
  return 0
}

# push_notify <event> [detail]
#   event : ralph_question | ralph_halted | ralph_completed | ralph_advanced | ralph_waiting
push_notify() {
  local event="$1"
  local detail="${2:-}"
  command -v curl >/dev/null 2>&1 || return 0
  if [[ -z "$NOTIFY_BASE_URL" || "$NOTIFY_BASE_URL" == "null" \
     || -z "$NOTIFY_JWT" || "$NOTIFY_JWT" == "null" \
     || -z "$NOTIFY_PROJECT_ID" || "$NOTIFY_PROJECT_ID" == "null" ]]; then
    # No OpenHands binding → fall back to the local CLI path so a purely-local
    # loop still produces an Autopilot-badged phone push (Fix C).
    push_notify_local "$event" "$detail"
    return 0
  fi
  local payload
  payload="$(EVENT="$event" PID="$NOTIFY_PROJECT_ID" DETAIL="$detail" python3 -c '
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
    "$NOTIFY_BASE_URL/api/v1/ralph/notify" \
    -H "Authorization: Bearer $NOTIFY_JWT" \
    -H 'Content-Type: application/json' \
    -d "$payload" 2>/dev/null || echo 000)"
  if [[ "$code" =~ ^2 ]]; then
    say "push notify ($event) -> HTTP $code"
  else
    warn "push notify ($event) -> HTTP $code (best-effort, ignored)"
  fi
  return 0
}

LOOP_BODY_SRC="$PROMPTS_DIR/loop_body.md"

# Runner config — Homer has exactly ONE runner: the self-contained OpenAI-
# compatible tool-using agent (homer_runner.py). runner.kind is accepted for
# forward-compat but only "openai" (preferred) and "python" (legacy alias) are
# recognized; anything else falls through to the same openai path with a warn.
RUNNER_KIND="$(json_get "$CONFIG" runner.kind)"
[[ -z "$RUNNER_KIND" || "$RUNNER_KIND" == "null" ]] && RUNNER_KIND="openai"

RUNNER_PY="$SCRIPT_DIR/${PFX}_runner.py"
# Sibling runners for the non-openai runner kinds (present only in ralph's
# skill folder; harmless to reference — only invoked when RUNNER_KIND selects them).
RUNNER_CLAUDE="$SCRIPT_DIR/${PFX}_runner_claude.sh"
RUNNER_OH="$SCRIPT_DIR/${PFX}_runner_openhands.sh"

# Claude-tmux runner config (only relevant when RUNNER_KIND=claude-tmux).
CLAUDE_IDLE_TIMEOUT="$(json_get "$CONFIG" runner.claude_idle_timeout_sec)"
[[ "$CLAUDE_IDLE_TIMEOUT" =~ ^[0-9]+$ ]] || CLAUDE_IDLE_TIMEOUT=300
CLAUDE_TOTAL_TIMEOUT="$(json_get "$CONFIG" runner.claude_total_timeout_sec)"
[[ "$CLAUDE_TOTAL_TIMEOUT" =~ ^[0-9]+$ ]] || CLAUDE_TOTAL_TIMEOUT=1800
CLAUDE_PANE_SIZE="$(json_get "$CONFIG" runner.claude_pane_size)"
[[ -z "$CLAUDE_PANE_SIZE" || "$CLAUDE_PANE_SIZE" == "null" ]] && CLAUDE_PANE_SIZE="220x60"
CLAUDE_USE_CHROME_RAW="$(json_get "$CONFIG" runner.claude_use_chrome)"
case "$CLAUDE_USE_CHROME_RAW" in
  false|False|FALSE|0) CLAUDE_USE_CHROME=0 ;;
  *)                   CLAUDE_USE_CHROME=1 ;;   # default ON (null/missing/true)
esac

# OpenHands-conversation runner config (only relevant when
# RUNNER_KIND=openhands-conversation).
OH_IDLE_TIMEOUT="$(json_get "$CONFIG" runner.openhands.idle_timeout_sec)"
[[ "$OH_IDLE_TIMEOUT" =~ ^[0-9]+$ ]] || OH_IDLE_TIMEOUT=300
OH_TOTAL_TIMEOUT="$(json_get "$CONFIG" runner.openhands.total_timeout_sec)"
[[ "$OH_TOTAL_TIMEOUT" =~ ^[0-9]+$ ]] || OH_TOTAL_TIMEOUT=1800


# OpenAI-compatible endpoint config.
ENDPOINT="$(json_get "$CONFIG" runner.endpoint)"
[[ -z "$ENDPOINT" || "$ENDPOINT" == "null" ]] && ENDPOINT="http://localhost:11434/v1"
API_KEY_ENV_VAR="$(json_get "$CONFIG" runner.api_key_env)"
[[ -z "$API_KEY_ENV_VAR" || "$API_KEY_ENV_VAR" == "null" ]] && API_KEY_ENV_VAR="${PFX_UC}_API_KEY"
API_KEY="${!API_KEY_ENV_VAR:-}"
[[ -z "$API_KEY" ]] && API_KEY="${!_apikey_var:-}"
if [[ -z "$API_KEY" ]]; then
  # Local servers (Ollama/LM Studio) ignore the key but the runner still sends
  # one, so default to a harmless placeholder rather than failing the loop.
  case "$ENDPOINT" in
    *localhost*|*127.0.0.1*|*0.0.0.0*) API_KEY="local" ;;
    *) warn "No API key in env var '$API_KEY_ENV_VAR' or ${PFX_UC}_API_KEY. Hosted-endpoint iterations will fail. Export it or use a local endpoint." ;;
  esac
fi
RUNNER_MAX_ROUNDS="$(json_get "$CONFIG" runner.max_rounds)"
[[ "$RUNNER_MAX_ROUNDS" =~ ^[0-9]+$ ]] || RUNNER_MAX_ROUNDS=60
RUNNER_MAX_TOKENS="$(json_get "$CONFIG" runner.max_tokens)"
[[ "$RUNNER_MAX_TOKENS" =~ ^[0-9]+$ ]] || RUNNER_MAX_TOKENS=8192
RUNNER_TEMPERATURE="$(json_get "$CONFIG" runner.temperature)"
[[ "$RUNNER_TEMPERATURE" =~ ^-?[0-9.]+$ ]] || RUNNER_TEMPERATURE="-1"
# Insecure TLS: explicit config flag OR auto for localhost/127.0.0.1 https.
RUNNER_INSECURE_RAW="$(json_get "$CONFIG" runner.insecure_tls)"
case "$RUNNER_INSECURE_RAW" in
  true|True|TRUE|1) RUNNER_INSECURE=1 ;;
  *)                RUNNER_INSECURE=0 ;;
esac

# MCP (Model Context Protocol) — optional. When runner.mcp.enabled is true AND
# runner.mcp.servers is a non-empty list, the runner spawns those stdio MCP
# servers and exposes their tools to the model IN ADDITION to the built-in six.
# This is what lets a local model do Marionette/Playwright E2E + other MCP work.
# We pass the project's own config.json as --mcp-config; homer_mcp.py reads the
# runner.mcp.servers list out of it. Empty/absent/disabled → no flag → pure
# code loop (identical to legacy behaviour).
RUNNER_MCP_ENABLED_RAW="$(json_get "$CONFIG" runner.mcp.enabled)"
RUNNER_MCP_SERVER_COUNT="$(python3 -c "
import json,sys
try:
    cfg=json.load(open('$CONFIG'))
    s=cfg.get('runner',{}).get('mcp',{}).get('servers',[])
    print(len([x for x in s if isinstance(x,dict) and x.get('enabled',True)]) if isinstance(s,list) else 0)
except Exception:
    print(0)
" 2>/dev/null || echo 0)"
RUNNER_MCP_CONFIG=""
case "$RUNNER_MCP_ENABLED_RAW" in
  true|True|TRUE|1)
    if [[ "$RUNNER_MCP_SERVER_COUNT" =~ ^[0-9]+$ ]] && (( RUNNER_MCP_SERVER_COUNT > 0 )); then
      RUNNER_MCP_CONFIG="$CONFIG"
      say "MCP enabled: $RUNNER_MCP_SERVER_COUNT server(s) will be exposed to the model each iter."
    else
      warn "runner.mcp.enabled=true but no enabled servers in runner.mcp.servers — running without MCP."
    fi
    ;;
esac

# PROJECT CONTEXT — optional. When runner.context.enabled is true, the runner
# loads this project's AGENTS.md/CLAUDE.md/.cursor/rules/etc. and prepends them
# to the model's system message (the same ambient guidance Claude Code
# auto-loads for Ralph). Scoped to THIS project only. Empty → no context load.
RUNNER_CONTEXT_ENABLED_RAW="$(json_get "$CONFIG" runner.context.enabled)"
RUNNER_CONTEXT_CONFIG=""
case "$RUNNER_CONTEXT_ENABLED_RAW" in
  true|True|TRUE|1)
    RUNNER_CONTEXT_CONFIG="$CONFIG"
    say "Project-context loading enabled: this repo's rules/AGENTS.md/CLAUDE.md will be injected each iter."
    ;;
esac

# ---------------------------------------------------------------------------
# Oracle Prime resolution (2026-06-02) — mid-iteration model takeover on spiral.
# When the in-process spiral detector in homer_runner.py sees the same (tool,arg)
# repeated oracle_prime.spiral_threshold rounds in a row, it SWAPS the model to a
# stronger "Oracle Prime" model that takes over the SAME conversation/tools/MCP
# and breaks the blocker, then hands back to the cheap worker. These vars are
# passed to the runner as --prime-* flags. Resolution is null-safe: any field
# left null in config falls back to the worker's value (so a local-only setup
# with Prime on the same endpoint still works).
# ---------------------------------------------------------------------------
PRIME_ENABLED_RAW="$(json_get "$CONFIG" oracle_prime.enabled)"
PRIME_ENABLED=0
case "$PRIME_ENABLED_RAW" in true|True|TRUE|1) PRIME_ENABLED=1 ;; esac

PRIME_MODEL=""
PRIME_ENDPOINT=""
PRIME_API_KEY=""
PRIME_THRESHOLD=3
# 2026-06-10: lowered 12→8 to force the expensive Prime model to hand back to the
# cheap worker sooner (more cost-effective). Override via oracle_prime.prime_max_rounds.
PRIME_MAX_ROUNDS=8
PRIME_INSECURE=0
# Prime profile NAME (openhands-conversation path only — 2026-06-10). The OH
# runner switches the running conversation to a saved profile by NAME (not a
# model string), so the loop-level Prime RESCUE on the OH path needs the Prime
# PROFILE name to export as OH_RESCUE_PROFILE. The python path uses PRIME_MODEL
# (a model string) instead; the two are independent and both null-safe.
PRIME_PROFILE_NAME=""
if [[ "$PRIME_ENABLED" -eq 1 ]]; then
  # Profile NAME (OH path): oracle_prime.profile_name → oracle.profile_name →
  # runner.openhands.profile_name (the worker's). Null/blank means "no rescue
  # profile resolvable" → the OH dispatch simply omits OH_RESCUE_PROFILE and the
  # rescue iter degrades to a normal worker iter (no regression vs today).
  PRIME_PROFILE_NAME="$(json_get "$CONFIG" oracle_prime.profile_name)"
  [[ -z "$PRIME_PROFILE_NAME" || "$PRIME_PROFILE_NAME" == "null" ]] && PRIME_PROFILE_NAME="$(json_get "$CONFIG" oracle.profile_name)"
  [[ -z "$PRIME_PROFILE_NAME" || "$PRIME_PROFILE_NAME" == "null" ]] && PRIME_PROFILE_NAME="$(json_get "$CONFIG" runner.openhands.oracle_profile_name)"

  # Model: oracle_prime.model → oracle.model → loop.oracle_model → runner.model.
  PRIME_MODEL="$(json_get "$CONFIG" oracle_prime.model)"
  [[ -z "$PRIME_MODEL" || "$PRIME_MODEL" == "null" ]] && PRIME_MODEL="$(json_get "$CONFIG" oracle.model)"
  [[ -z "$PRIME_MODEL" || "$PRIME_MODEL" == "null" ]] && PRIME_MODEL="$(json_get "$CONFIG" loop.oracle_model)"
  [[ -z "$PRIME_MODEL" || "$PRIME_MODEL" == "null" ]] && PRIME_MODEL="$(json_get "$CONFIG" runner.model)"

  # Endpoint: oracle_prime.endpoint → oracle.endpoint → runner.endpoint (the worker's).
  PRIME_ENDPOINT="$(json_get "$CONFIG" oracle_prime.endpoint)"
  [[ -z "$PRIME_ENDPOINT" || "$PRIME_ENDPOINT" == "null" ]] && PRIME_ENDPOINT="$(json_get "$CONFIG" oracle.endpoint)"
  [[ -z "$PRIME_ENDPOINT" || "$PRIME_ENDPOINT" == "null" ]] && PRIME_ENDPOINT="$ENDPOINT"

  # API key: resolve oracle_prime.api_key_env → oracle.api_key_env → worker's key.
  _prime_key_env="$(json_get "$CONFIG" oracle_prime.api_key_env)"
  [[ -z "$_prime_key_env" || "$_prime_key_env" == "null" ]] && _prime_key_env="$(json_get "$CONFIG" oracle.api_key_env)"
  if [[ -n "$_prime_key_env" && "$_prime_key_env" != "null" ]]; then
    PRIME_API_KEY="${!_prime_key_env:-}"
  fi
  # Fall back to the worker key when Prime shares the worker's endpoint or named no key.
  [[ -z "$PRIME_API_KEY" ]] && PRIME_API_KEY="$API_KEY"

  _pt="$(json_get "$CONFIG" oracle_prime.spiral_threshold)";  [[ "$_pt" =~ ^[0-9]+$ ]] && PRIME_THRESHOLD="$_pt"
  _pm="$(json_get "$CONFIG" oracle_prime.prime_max_rounds)";  [[ "$_pm" =~ ^[0-9]+$ ]] && PRIME_MAX_ROUNDS="$_pm"

  case "$PRIME_ENDPOINT" in https://localhost*|https://127.0.0.1*|https://0.0.0.0*) PRIME_INSECURE=1 ;; esac

  say "Oracle Prime ENABLED: model='$PRIME_MODEL' endpoint='$PRIME_ENDPOINT' profile='${PRIME_PROFILE_NAME:-<none>}' threshold=$PRIME_THRESHOLD max_rounds=$PRIME_MAX_ROUNDS"
fi

# Hang detection tunables (overridable via config).
# NOTE: these are initial defaults — the actual values used per-iter are
# re-read from config.json inside run_one_iter() so you can edit
# .${PFX}/config.json mid-loop and have the new values take effect on the
# very next iteration (no restart needed). See refresh_hang_tunables()
# below.
HANG_TIMEOUT_SEC=1800
HANG_STALL_SEC=300

# Smart-extension (added 2026-05-22): instead of killing immediately at
# HANG_TIMEOUT_SEC, the watchdog now checks whether the agent is genuinely
# productive (agent.log growing in the last HANG_PRODUCTIVE_WINDOW_SEC). If
# productive, extend by HANG_PRODUCTIVE_EXTEND_SEC. Repeat up to
# HANG_MAX_EXTENSIONS times, capped at HANG_MAX_TOTAL_SEC. This stops us
# losing 30 min of real work to the hard ceiling while still killing
# genuinely-stuck/spinning loops at the original boundary.
#
# Defaults: 30 min soft → +20 min × 3 → 90 min hard cap.
# Disable by setting loop.hang_max_extensions=0 in config.json (falls back
# to the old "kill at HANG_TIMEOUT_SEC" behavior).
HANG_MAX_TOTAL_SEC=5400
HANG_PRODUCTIVE_WINDOW_SEC=60
HANG_PRODUCTIVE_GROW_BYTES=1000
HANG_PRODUCTIVE_EXTEND_SEC=1200
HANG_MAX_EXTENSIONS=3

# Network-resilience tunables (loop.network.*). These let the loop survive
# arbitrary-length outages: before every iter we probe the configured endpoint
# (or loop.network.check_url if set), and if it's unreachable we sleep
# `retry_interval_sec` and re-probe — indefinitely, until either:
#   1. The endpoint becomes reachable again (loop continues normally), OR
#   2. The user touches .${PFX}/STOP (graceful stop honored mid-wait), OR
#   3. The driver process is killed (kill -9, machine shutdown, etc.)
# There is NO max-wait cap — overnight outages / a sleeping local server must
# not kill the loop.

# Derive a probe URL (scheme://host[:port]/) from an endpoint like
# "http://localhost:11434/v1". Falls back to the endpoint itself if parsing
# fails. This is what we probe when loop.network.check_url is left empty.
_derive_check_url() {
  local ep="$1"
  python3 - "$ep" <<'PY' 2>/dev/null || echo "$ep"
import sys
from urllib.parse import urlparse
u = urlparse(sys.argv[1])
if u.scheme and u.netloc:
    print(f"{u.scheme}://{u.netloc}/")
else:
    print(sys.argv[1])
PY
}

NET_CHECK_URL="$(_derive_check_url "$ENDPOINT")"
NET_CHECK_TIMEOUT_SEC=5
NET_RETRY_INTERVAL_SEC=60

# Re-read hang + network tunables from config (called at the start of each
# iter so .${PFX}/config.json edits are picked up live).
refresh_hang_tunables() {
  local v
  v="$(json_get "$CONFIG" loop.hang_timeout_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_TIMEOUT_SEC="$v" || HANG_TIMEOUT_SEC=1800
  v="$(json_get "$CONFIG" loop.hang_stall_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_STALL_SEC="$v" || HANG_STALL_SEC=300
  # Smart-extension tunables (all optional — defaults disable nothing).
  v="$(json_get "$CONFIG" loop.hang_max_total_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_MAX_TOTAL_SEC="$v" || HANG_MAX_TOTAL_SEC=5400
  v="$(json_get "$CONFIG" loop.hang_productive_window_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_PRODUCTIVE_WINDOW_SEC="$v" || HANG_PRODUCTIVE_WINDOW_SEC=60
  v="$(json_get "$CONFIG" loop.hang_productive_grow_bytes)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_PRODUCTIVE_GROW_BYTES="$v" || HANG_PRODUCTIVE_GROW_BYTES=1000
  v="$(json_get "$CONFIG" loop.hang_productive_extend_seconds)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_PRODUCTIVE_EXTEND_SEC="$v" || HANG_PRODUCTIVE_EXTEND_SEC=1200
  v="$(json_get "$CONFIG" loop.hang_max_extensions)"
  [[ "$v" =~ ^[0-9]+$ ]] && HANG_MAX_EXTENSIONS="$v" || HANG_MAX_EXTENSIONS=3
  v="$(json_get "$CONFIG" loop.network.check_url)"
  if [[ -n "$v" && "$v" != "null" ]]; then
    NET_CHECK_URL="$v"
  else
    NET_CHECK_URL="$(_derive_check_url "$ENDPOINT")"
  fi
  v="$(json_get "$CONFIG" loop.network.check_timeout_sec)"
  [[ "$v" =~ ^[0-9]+$ ]] && NET_CHECK_TIMEOUT_SEC="$v" || NET_CHECK_TIMEOUT_SEC=5
  v="$(json_get "$CONFIG" loop.network.retry_interval_sec)"
  [[ "$v" =~ ^[0-9]+$ ]] && NET_RETRY_INTERVAL_SEC="$v" || NET_RETRY_INTERVAL_SEC=60
}
refresh_hang_tunables  # initial read at startup

# REQUEST-AWARE LIVENESS (2026-06-07)
# -----------------------------------
# A long, legitimately-quiet in-flight model call (cold bridge worker + big
# first-call context can take 30-200s to first byte) makes agent.log stop
# growing — which the byte-growth productivity check below mistakes for a
# deadlock and KILLS, even though the agent is just waiting on the model
# (incident 2026-06-07: iter-1 killed at 1865s mid-206s cold-start round, 0/3
# extensions used). The python runners now emit an API heartbeat so the log
# keeps growing; this is the SECOND line of defence for runner kinds that don't
# (claude-tmux / openhands) or if a heartbeat thread ever dies.
#
# Returns 0 (TRUE — a model request is in flight) if the tail of agent.log shows
# a "calling API" / "waiting on model API" marker that has NO matching "finish="
# AFTER it. Returns non-zero otherwise. Cheap: only scans the last 60 lines.
_request_in_flight() {
  local logf="$1"
  [[ -f "$logf" ]] || return 1
  # Last line index that STARTS a request vs last line that FINISHES one.
  # awk tracks the most recent line number for each marker; if a start marker
  # is more recent than the last finish, a call is in flight.
  awk '
    /round [0-9]+: calling API/      { start = NR }
    /waiting on model API/           { start = NR }   # python runner heartbeat
    /waiting on agent turn/          { start = NR }   # openhands runner heartbeat
    /round [0-9]+: finish=/          { fin   = NR }
    /API call failed|API unreachable|RUNNER FATAL/ { fin = NR }   # errored call is not "in flight"
    END { if (start > fin) exit 0; else exit 1 }
  ' <(tail -n 60 "$logf" 2>/dev/null)
}

# Returns 0 (success) if the configured API endpoint is reachable, non-zero
# otherwise. "Reachable" means curl gets ANY HTTP response — 4xx/5xx are fine,
# they prove DNS+TCP+TLS all work. Only network-layer failures (DNS, connect-
# refused, timeout) count as offline. Treats curl exit codes 6/7/28/35/56 as
# offline; anything else (including non-2xx HTTP) as online.
_api_reachable() {
  local code
  # -s silent, -o discard body, --head HEAD. We only care about curl's exit
  # code, not the HTTP status. For local/self-signed https endpoints add -k so
  # a self-signed cert doesn't read as "offline".
  local insecure_probe=()
  case "$NET_CHECK_URL" in
    https://localhost*|https://127.0.0.1*|https://0.0.0.0*) insecure_probe=(-k) ;;
  esac
  [[ "${RUNNER_INSECURE:-0}" -eq 1 ]] && insecure_probe=(-k)
  curl -sS ${insecure_probe[@]+"${insecure_probe[@]}"} -o /dev/null --head --max-time "$NET_CHECK_TIMEOUT_SEC" "$NET_CHECK_URL" >/dev/null 2>&1
  code=$?
  case "$code" in
    0)     return 0 ;;                       # got an HTTP response — online
    22)    return 0 ;;                       # HTTP error status (4xx/5xx) — online, just unhappy
    6|7|28|35|56) return 1 ;;                # DNS/connect/timeout/SSL/recv failures — offline
    *)     return 1 ;;                       # unknown — treat as offline (fail-safe)
  esac
}

# Wait indefinitely for the API to come back online. Sleeps NET_RETRY_INTERVAL_SEC
# between probes. Honors the STOP file (caller should check $? — non-zero means
# STOP was requested while waiting; caller should exit cleanly).
# Prints a heartbeat to runner.log every probe so `tail -f runner.log` shows
# progress during an outage.
# Returns 0 once API is reachable, 1 if STOP_FILE appeared mid-wait.
_wait_for_api() {
  if _api_reachable; then
    return 0
  fi
  local waited=0
  local started_at
  started_at=$(date +%s)
  warn "Network probe failed: $NET_CHECK_URL unreachable. Waiting ${NET_RETRY_INTERVAL_SEC}s between retries (indefinite)."
  json_set "$STATE" "status" "waiting_for_network"
  push_notify ralph_waiting "endpoint unreachable (network/quota) — waiting, will auto-resume when available" 2>/dev/null || true
  while true; do
    # Honor STOP file mid-wait so the user can still ${PFX}_stop.sh.
    if [[ -f "$STOP_FILE" ]]; then
      warn "STOP detected while waiting for network. Exiting wait."
      json_set "$STATE" "status" "stopped"
      return 1
    fi
    sleep "$NET_RETRY_INTERVAL_SEC"
    waited=$((waited + NET_RETRY_INTERVAL_SEC))
    if _api_reachable; then
      local total=$(( $(date +%s) - started_at ))
      say "Network restored after ${total}s offline. Resuming loop."
      json_set "$STATE" "status" "running"
      json_set "$STATE" "last_network_outage_sec" "$total"
      return 0
    fi
    # Heartbeat every probe — visible in `tail -f runner.log`.
    say "  ⏳ still offline (waited ${waited}s, $NET_CHECK_URL still unreachable). Will retry in ${NET_RETRY_INTERVAL_SEC}s."
  done
}

# Scan an iter's agent.log for API-error fingerprints. Returns 0 if the log
# contains evidence the agent died because of network issues (so the iter
# should be classified ${PFX_UC}_API_OFFLINE, NOT a failure). Returns 1 otherwise.
_iter_log_indicates_api_offline() {
  local log_file="$1"
  [[ -f "$log_file" ]] || return 1
  # Patterns the runner / underlying SDK emits when it can't reach the endpoint.
  # Anchored loosely so we catch variants (e.g. "Unable to connect to API").
  grep -qiE 'FailedToOpenSocket|ConnectionRefused|Unable to connect to API|ENETDOWN|ENETUNREACH|getaddrinfo ENOTFOUND|Could not resolve host|API Error.*[Cc]onnection' "$log_file"
}

# Scan an iter's agent.log for Claude-Max-quota / session-limit / quota-style
# fingerprints. Returns 0 if the iter died because the user hit a quota,
# rate-limit, overloaded API, or auth-related block that's expected to self-
# heal via a sleep-and-retry (i.e. transient, like ${PFX_UC}_API_OFFLINE). Returns
# 1 otherwise. No consecutive-failure penalty when this returns 0.
#
# Design (2026-05-25 v2 — broadened but with prose-immunity):
#
# We look only at the LAST 80 LINES of agent.log (real error output always
# lives at the tail when an iter died of an API failure). This alone
# eliminates most false positives — even if a PRD or doc-read earlier in
# the iter mentions "401" or "rate limit", that text won't be in the tail.
#
# Two-pass match:
#
#   Pass A (verbatim Claude TUI/CLI strings) — these phrasings are
#     distinctive enough that prose mentions are near-impossible. Match
#     anywhere in the tail.
#       - "hit your session limit"
#       - "session limit · resets"           (note the · separator)
#       - "/usage-credits to finish"
#       - "Claude is currently overloaded"
#
#   Pass B (ambiguous patterns — HTTP codes, generic words). Require BOTH:
#     1. A "runtime error envelope" anchor — shapes that ONLY appear in
#        genuine SDK / CLI error output, never in user prose or markdown:
#          - "API Error:" at start of line          (Claude CLI)
#          - "anthropic.XError:" at start of line   (Python SDK exception)
#          - "[A-Z]+Error:" / "Exception:"          (other SDKs)
#          - "HTTP/<ver> <code>" raw response line
#          - JSON error envelope: {"type":"error"... / "type":"rate_limit_error"
#     2. AT LEAST ONE quota-shaped keyword anywhere in the tail:
#          - HTTP 401 / 403 / 429 / 529 as a whole word
#          - "usage limit reached"
#          - "rate limit (exceeded|hit|reached)"
#          - "quota (exceeded|exhausted|reached)"
#          - "credits (exhausted|depleted|out|low)"
#          - "too many requests"
#          - "authentication error|failed"
#          - "invalid api key" / "insufficient_quota"
#          - "tokens remaining: 0"
#
# Both anchors must be present in the same tail window — this is the key
# false-positive defense. A PRD that documents error codes in a markdown
# table won't match because there's no "API Error:" or HTTP response line
# preceding the codes. An agent that edits a file named RateLimitError.ts
# won't match because there's no JSON error envelope or stack trace.
#
# If you trip a false positive: add a NEGATIVE test case to
# ~/.cursor/skills/homer/tests/quota_regex_test.sh and tighten the anchors.
# If you miss a real quota event: add the new wording to Pass A (preferred)
# or to the Pass-B keyword list.
_iter_log_indicates_quota_blocked() {
  local log_file="$1"
  [[ -f "$log_file" ]] || return 1
  local tail_text
  tail_text="$(tail -n 80 "$log_file" 2>/dev/null)"
  [[ -z "$tail_text" ]] && return 1

  # Pass A — verbatim Claude TUI/CLI fingerprints.
  if echo "$tail_text" | grep -qE 'hit your session limit|session limit · resets|/usage-credits to finish|Claude is currently overloaded'; then
    return 0
  fi

  # Pass B — runtime error envelope + quota keyword (both required).
  if echo "$tail_text" | grep -qE \
      '^\s*(API Error|anthropic\.[A-Za-z]+Error|[A-Z][a-zA-Z]+Error|Error|Exception):|^\s*HTTP/[0-9.]+[[:space:]]+[0-9]{3}|^\s*\{[[:space:]]*"(type|error|status_code)"[[:space:]]*:|"type"[[:space:]]*:[[:space:]]*"error"|"type"[[:space:]]*:[[:space:]]*"(rate_limit|authentication|overloaded|permission)_error"' \
     && echo "$tail_text" | grep -qiE \
      '\b(401|403|429|529)\b|usage limit reached|rate[ _-]?limit[^[:alnum:]]{0,40}(exceeded|hit|reached)|quota.{0,30}(exceeded|exhausted|reached)|credits?.{0,30}(exhausted|depleted|out|low)|too[ _-]many[ _-]requests|authentication[ _-]?(error|failed)|invalid[ _-]?api[ _-]?key|insufficient_quota|tokens?[ _-]remaining[[:space:]]*:[[:space:]]*0'; then
    return 0
  fi
  return 1
}

# Parse the quota-reset time from an iter's agent.log (if Claude printed one).
# Echoes a string like "8:10pm Pacific/Auckland" or empty if none found.
# Best-effort; the timezone hint helps the human diagnose but we don't try
# to compute the absolute reset time in bash (timezone math is hard).
_iter_log_quota_reset_hint() {
  local log_file="$1"
  [[ -f "$log_file" ]] || return 0
  # Match patterns like "resets 8:10pm" or "resets at 14:30 UTC".
  grep -oE 'resets[[:space:]]+(at[[:space:]]+)?[0-9]{1,2}:[0-9]{2}[[:space:]]*(am|pm|AM|PM)?([[:space:]]+[A-Za-z_/]+)?' "$log_file" \
    | head -1 \
    | sed -E 's/^resets[[:space:]]+(at[[:space:]]+)?//'
}

QUESTIONS_DIR=".${PFX}/questions"
mkdir -p "$QUESTIONS_DIR/pending" "$QUESTIONS_DIR/answered" "$QUESTIONS_DIR/resolved" "$QUESTIONS_DIR/logs"

# Defensive helper — git doesn't track empty dirs, so a `git pull` or `git checkout`
# during a long-running loop can silently delete these. Every place that writes a
# question file must call this first, otherwise the heredoc `cat > "$q_file"` will
# fail with "No such file or directory" and the entire driver process crashes.
# (Bug observed 2026-05-21 on genesisind homer loop iter 25: hang_detector wrote to
# .${PFX}/questions/pending/Q-...md but the directory had been deleted by auto-git-sync
# pulling from origin where empty dirs don't exist. Whole loop driver exited.)
ensure_questions_dirs() {
  mkdir -p "$QUESTIONS_DIR/pending" "$QUESTIONS_DIR/answered" "$QUESTIONS_DIR/resolved" "$QUESTIONS_DIR/logs"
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

  # CROSS-LAYER TRACE CORRELATION (2026-06-07)
  # Stamp a stable per-iter trace id the openai runner forwards to the model
  # endpoint as the X-CPB-Homer-Trace header (see homer_runner.py). A claude-
  # pty-bridge backend logs request headers, so you can grep this exact id to
  # tie one iteration's model calls back to their bridge request_log rows. Pure
  # metadata: any endpoint that doesn't know the header ignores it. Harmless for
  # the claude-tmux/openhands runners (they never read it).
  local iter_trace_id="${PROJECT_NAME}:${CURRENT_BRANCH}:iter$(printf '%03d' "$iter_num")"

  # Re-read hang tunables from config — supports live-editing
  # .${PFX}/config.json mid-loop without a restart.
  refresh_hang_tunables

  # Detect a loop-level Prime iter early (needed both for the prompt addendum
  # and for the model/endpoint override further down). Depends only on globals.
  local prime_iter_active=0
  if [[ -n "${PRIME_ITER_REASON:-}" && "${PRIME_ENABLED:-0}" -eq 1 ]]; then
    prime_iter_active=1
  fi

  {
    echo "# Homer iteration $iter_num — $(ts_human)"
    echo "# Project: $PROJECT_NAME"
    echo "# Branch: $CURRENT_BRANCH"
    echo "# Iteration log dir: $iter_dir"
    echo ""
    cat "$LOOP_BODY_SRC"
    # Loop-level Oracle Prime rescue briefing. Prepended context so the strong
    # model knows WHY it was called and what the cheap worker kept failing at.
    if [[ "$prime_iter_active" -eq 1 ]]; then
      echo ""
      echo "---"
      echo ""
      echo "## ⭐ ORACLE PRIME RESCUE ITERATION — read this FIRST"
      echo ""
      echo "You are **Oracle Prime**, a stronger model, taking over because the cheap worker"
      echo "model has been **failing the same task iteration after iteration** without making"
      echo "real progress (a loop-level spiral). Reason this rescue fired:"
      echo ""
      echo "> ${PRIME_ITER_REASON}"
      echo ""
      echo "Your job for THIS iteration:"
      echo ""
      echo "1. **Diagnose the real blocker.** Read the last 2-3 iters' \`agent.log\` in"
      echo "   \`.${PFX}/iterations/\`, the bottom of \`.${PFX}/journal.md\`, and the bottom of"
      echo "   \`.${PFX}/guardrails.md\`. The cheap worker's repeated approach is almost"
      echo "   certainly wrong — do NOT just repeat it harder."
      echo "2. **Fix the actual problem** with your stronger reasoning. Make the concrete edits,"
      echo "   run the build/test, and get the task to genuinely PASS (tests + lint green, or"
      echo "   the task's real acceptance criteria met)."
      echo "3. **Record a durable lesson.** Append a short, specific lesson to the bottom of"
      echo "   \`.${PFX}/guardrails.md\` (a fenced \`### [date] LESSON\` block) describing the"
      echo "   correct approach, so the cheap worker doesn't re-spiral on the same thing."
      echo "4. **Hand back.** Once the task genuinely passes, finish normally (${PFX_UC}_ITER_DONE)."
      echo "   The loop returns control to the cheap worker for the next task. You do NOT need to"
      echo "   solve every remaining task — just break THIS deadlock and leave a clear trail."
      echo ""
      echo "You have full tool access (shell, MCP, file edits). Be decisive and concrete."
      echo ""
      echo "---"
      echo ""
    fi
  } > "$prompt_file"

  # Spawn the runner. Homer has a single runner: the OpenAI-compatible
  # tool-using agent (homer_runner.py). It talks to runner.endpoint with
  # runner.model and the key from $API_KEY_ENV_VAR over http:// or https://.
  : > "$ITER_LOG"

  # Model resolution priority: --model flag (MODEL env) → runner.model → loop.default_model.
  local model_arg="$MODEL"
  if [[ -z "$model_arg" || "$model_arg" == "auto" ]]; then
    model_arg="$(json_get "$CONFIG" runner.model)"
  fi
  if [[ -z "$model_arg" || "$model_arg" == "null" ]]; then
    model_arg="$(json_get "$CONFIG" loop.default_model)"
  fi
  if [[ -z "$model_arg" || "$model_arg" == "null" || "$model_arg" == "auto" ]]; then
    warn "No model configured (runner.model / loop.default_model both empty). Iter will likely fail."
    model_arg="gpt-4o"
  fi

  # Fallback models (2026-06-02): comma-separated sibling models the runner
  # tries when `model_arg` exhausts its 429 retry budget (its account/worker
  # pool is DOWN, not a transient blip). Resolves runner.fallback_models →
  # loop.fallback_models. Stored as a JSON array in config; flatten to CSV.
  # This is what makes the loop survive a single model variant going workerless
  # (the 2026-06-02 cp/claude-sonnet-4-6-high 'no live workers' incident) —
  # instead of hard-failing, the runner reaches for a healthy sibling model.
  local iter_fallback_csv=""
  iter_fallback_csv="$(json_get_csv "$CONFIG" runner.fallback_models 2>/dev/null)"
  [[ -z "$iter_fallback_csv" ]] && iter_fallback_csv="$(json_get_csv "$CONFIG" loop.fallback_models 2>/dev/null)"

  # ---------------------------------------------------------------------- #
  # LOOP-LEVEL ORACLE PRIME TAKEOVER
  # When the loop detects a higher-order spiral (the SAME task failing iter
  # after iter — see PRIME_ITER_REASON set at the consecutive-failure /
  # same-task-hang escalation points below), it runs THIS ENTIRE ITERATION
  # with the strong Prime model as the worker, from round 1. This is distinct
  # from the in-iter Prime takeover (which fires on a same-tool×3 spiral
  # WITHIN one iter). Loop-level Prime fixes the case where the cheap worker
  # ends each iter "cleanly" but never actually makes progress on the task.
  # The override is for ONE iter only; PRIME_ITER_REASON is cleared by the
  # caller after the iter runs, handing control back to the cheap worker.
  # prime_iter_active was computed at the top of run_one_iter (used for the
  # prompt addendum). Here we apply the model/endpoint/key override.
  local iter_endpoint="$ENDPOINT"
  local iter_api_key="$API_KEY"
  local iter_insecure="$RUNNER_INSECURE"
  if [[ "$prime_iter_active" -eq 1 ]]; then
    say "  ⭐ LOOP-LEVEL ORACLE PRIME: running iter $iter_num with Prime model '$PRIME_MODEL' (reason: $PRIME_ITER_REASON)"
    model_arg="$PRIME_MODEL"
    iter_endpoint="$PRIME_ENDPOINT"
    iter_api_key="$PRIME_API_KEY"
    iter_insecure="${PRIME_INSECURE:-0}"
  fi


  # Insecure-TLS decision: explicit flag OR auto for localhost https.
  # Uses iter_insecure (Prime's value during a loop-level Prime iter).
  local insecure_flag=()
  if [[ "$iter_insecure" -eq 1 ]]; then
    insecure_flag=(--insecure)
  fi
  # (homer_runner.py also auto-enables insecure for localhost/127.0.0.1 itself,
  #  so http:// and self-signed-localhost https:// both Just Work.)

  # MCP flag: pass the project config so the runner can spawn MCP servers and
  # expose their tools to the model. Empty when MCP is disabled/absent → the
  # runner gets no --mcp-config and runs with just its six built-in tools.
  local mcp_flag=()
  if [[ -n "$RUNNER_MCP_CONFIG" ]]; then
    mcp_flag=(--mcp-config "$RUNNER_MCP_CONFIG")
  fi

  # Project-context flag: load this repo's rules/guides when enabled.
  local context_flag=()
  if [[ -n "$RUNNER_CONTEXT_CONFIG" ]]; then
    context_flag=(--context-config "$RUNNER_CONTEXT_CONFIG")
  fi

  # Oracle Prime flags: enable mid-iteration model takeover on spiral. Only
  # passed when oracle_prime.enabled=true. The runner stays 100% backward
  # compatible when these are absent (no takeover, just the advisory injection).
  # During a LOOP-LEVEL Prime iter (prime_iter_active=1) we do NOT pass the
  # in-iter spiral flags: Prime is already the worker, so there's nothing to
  # "take over" to — the in-iter mechanism would be a no-op / confusing.
  local prime_flags=()
  if [[ "${PRIME_ENABLED:-0}" -eq 1 && "$prime_iter_active" -eq 0 ]]; then
    prime_flags=(
      --prime-model "$PRIME_MODEL"
      --prime-endpoint "$PRIME_ENDPOINT"
      --prime-api-key "$PRIME_API_KEY"
      --prime-spiral-threshold "$PRIME_THRESHOLD"
      --prime-max-rounds "$PRIME_MAX_ROUNDS"
    )
    [[ "${PRIME_INSECURE:-0}" -eq 1 ]] && prime_flags+=(--prime-insecure)
  fi

  # Model-failover flag: pass the resolved fallback CSV so the runner can switch
  # to a healthy sibling model if the primary's worker pool 429s out.
  local fallback_flag=()
  if [[ -n "$iter_fallback_csv" ]]; then
    fallback_flag=(--fallback-models "$iter_fallback_csv")
  fi

  # ── UNIFIED RUNNER DISPATCH ──────────────────────────────────────────────
  # openai|python  → the self-contained OpenAI-compatible tool-using agent
  #                  (<pfx>_runner.py) with Homer's full flag set (insecure /
  #                  MCP / project-context / Oracle-Prime / fallback-models).
  #                  This drives local models, hosted models, AND Claude exposed
  #                  via an OpenAI-compatible bridge URL — the "3 endpoints" path.
  # claude-tmux    → drives Claude Code interactively in tmux (Mac/Anthropic).
  # openhands-conversation → drives the user's per-user OpenHands conversation.
  # default        → unknown kind ⇒ fall back to the openai/python agent.
  local agent_pid
  case "$RUNNER_KIND" in
    openai|python)
      env "${PFX_UC}_API_KEY=$iter_api_key" \
          HOMER_TRACE_ID="$iter_trace_id" \
          HOMER_TRACE_ROLE="worker" \
        python3 "$RUNNER_PY" \
          --prompt-file "$prompt_file" \
          --workspace "$PROJECT_ROOT" \
          --endpoint "$iter_endpoint" \
          --model "$model_arg" \
          --api-key "$iter_api_key" \
          --max-rounds "$RUNNER_MAX_ROUNDS" \
          --max-tokens "$RUNNER_MAX_TOKENS" \
          --temperature "$RUNNER_TEMPERATURE" \
          ${insecure_flag[@]+"${insecure_flag[@]}"} \
          ${mcp_flag[@]+"${mcp_flag[@]}"} \
          ${context_flag[@]+"${context_flag[@]}"} \
          ${prime_flags[@]+"${prime_flags[@]}"} \
          ${fallback_flag[@]+"${fallback_flag[@]}"} \
          --verbose \
          > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
    claude-tmux)
      # Claude runner ignores --model (uses Claude Max sub directly via the CLI default).
      [[ -x "$RUNNER_CLAUDE" ]] || { warn "claude-tmux runner missing/non-exec: $RUNNER_CLAUDE"; ITER_HUNG=1; return; }
      local chrome_flag=()
      [[ "${CLAUDE_USE_CHROME:-1}" -eq 1 ]] && chrome_flag=(--chrome)
      # Smart-extension: the runner's own total-timeout must outlast the outer
      # (extendable) watchdog ceiling so the outer watchdog always fires first.
      local effective_runner_total="${CLAUDE_TOTAL_TIMEOUT:-1800}"
      local outer_max_plus_buffer=$((HANG_MAX_TOTAL_SEC + 120))
      if (( effective_runner_total < outer_max_plus_buffer )); then
        effective_runner_total="$outer_max_plus_buffer"
      fi
      "$RUNNER_CLAUDE" \
        --prompt-file "$prompt_file" \
        --workspace "$PROJECT_ROOT" \
        --idle-timeout-sec "${CLAUDE_IDLE_TIMEOUT:-300}" \
        --total-timeout-sec "$effective_runner_total" \
        --pane-size "${CLAUDE_PANE_SIZE:-220x60}" \
        "${chrome_flag[@]}" \
        --verbose \
        > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
    openhands-conversation)
      [[ -x "$RUNNER_OH" ]] || { warn "openhands-conversation runner missing/non-exec: $RUNNER_OH"; ITER_HUNG=1; return; }
      local oh_effective_total="${OH_TOTAL_TIMEOUT:-1800}"
      local oh_outer_max_plus_buffer=$((HANG_MAX_TOTAL_SEC + 120))
      if (( oh_effective_total < oh_outer_max_plus_buffer )); then
        oh_effective_total="$oh_outer_max_plus_buffer"
      fi
      # LOOP-LEVEL ORACLE PRIME RESCUE on the OH path (2026-06-10 fix). The
      # python runner gets the rescue via model_arg=$PRIME_MODEL above, but the
      # OH runner switches conversation profiles by NAME, so it reads the Prime
      # profile from the OH_RESCUE_PROFILE env var (see ralph_runner_openhands.sh
      # oh_main §4.6/§4.7.2). Without this export the loop-level rescue was a
      # silent no-op on production Autopilot — the cheap worker just kept failing
      # the same task forever. We export it ONLY for a rescue iter, ONLY when a
      # Prime profile actually resolved; otherwise the env var is unset and the
      # OH path is byte-for-byte unchanged.
      local oh_rescue_env=()
      if [[ "$prime_iter_active" -eq 1 ]]; then
        if [[ -n "$PRIME_PROFILE_NAME" && "$PRIME_PROFILE_NAME" != "null" ]]; then
          say "  ⭐ LOOP-LEVEL ORACLE PRIME (OH): running iter $iter_num under Prime profile '$PRIME_PROFILE_NAME' (reason: $PRIME_ITER_REASON)"
          oh_rescue_env=(OH_RESCUE_PROFILE="$PRIME_PROFILE_NAME")
        else
          warn "loop-level Prime rescue requested but no oracle_prime.profile_name resolved — OH iter will run as the normal worker (set oracle_prime.profile_name to enable OH rescue)"
        fi
      fi
      env ${oh_rescue_env[@]+"${oh_rescue_env[@]}"} \
        "$RUNNER_OH" \
        --prompt-file "$prompt_file" \
        --workspace "$PROJECT_ROOT" \
        --idle-timeout-sec "${OH_IDLE_TIMEOUT:-300}" \
        --total-timeout-sec "$oh_effective_total" \
        --verbose \
        > "$ITER_LOG" 2>&1 &
      agent_pid=$!
      ;;
    *)
      warn "unknown runner.kind '$RUNNER_KIND' — defaulting to the openai/python agent"
      env "${PFX_UC}_API_KEY=$iter_api_key" \
          HOMER_TRACE_ID="$iter_trace_id" \
          HOMER_TRACE_ROLE="worker" \
        python3 "$RUNNER_PY" \
          --prompt-file "$prompt_file" \
          --workspace "$PROJECT_ROOT" \
          --endpoint "$iter_endpoint" \
          --model "$model_arg" \
          --api-key "$iter_api_key" \
          --max-rounds "$RUNNER_MAX_ROUNDS" \
          --max-tokens "$RUNNER_MAX_TOKENS" \
          --temperature "$RUNNER_TEMPERATURE" \
          ${insecure_flag[@]+"${insecure_flag[@]}"} \
          ${mcp_flag[@]+"${mcp_flag[@]}"} \
          ${context_flag[@]+"${context_flag[@]}"} \
          ${prime_flags[@]+"${prime_flags[@]}"} \
          ${fallback_flag[@]+"${fallback_flag[@]}"} \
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

  # Smart-extension state (per-iter — resets each iter).
  # current_total_limit starts at HANG_TIMEOUT_SEC and can be bumped up by
  # HANG_PRODUCTIVE_EXTEND_SEC each time we detect a productive agent at the
  # soft ceiling. Cap at HANG_MAX_TOTAL_SEC AND HANG_MAX_EXTENSIONS.
  local current_total_limit="$HANG_TIMEOUT_SEC"
  local extensions_used=0
  # productive_check_baseline: agent.log size at the moment we crossed the
  # most-recent soft ceiling. Used to compute "did the log grow ≥
  # HANG_PRODUCTIVE_GROW_BYTES in the last HANG_PRODUCTIVE_WINDOW_SEC?"
  local productive_check_baseline_size=-1
  local productive_check_baseline_time=0

  while kill -0 "$agent_pid" 2>/dev/null; do
    sleep 5
    local now
    now=$(date +%s)
    local elapsed=$((now - start_time))

    # Hard total-time cap. Distinguished from stall-hang because the agent
    # may be actively working (e.g. large SCP, Docker build, long test run).
    # Different reason → different question template so the oracle gets the
    # truth: "out of time budget" vs "stuck waiting on something".
    #
    # Smart-extension (2026-05-22): instead of killing at HANG_TIMEOUT_SEC,
    # check whether the agent is genuinely productive. If yes, extend by
    # HANG_PRODUCTIVE_EXTEND_SEC. Cap at HANG_MAX_TOTAL_SEC and
    # HANG_MAX_EXTENSIONS. Disable by setting hang_max_extensions=0.
    if (( elapsed > current_total_limit )); then
      local should_extend=0
      if (( HANG_MAX_EXTENSIONS > 0 \
            && extensions_used < HANG_MAX_EXTENSIONS \
            && (current_total_limit + HANG_PRODUCTIVE_EXTEND_SEC) <= HANG_MAX_TOTAL_SEC )); then
        # Check productivity: did agent.log grow by ≥ HANG_PRODUCTIVE_GROW_BYTES
        # in the last HANG_PRODUCTIVE_WINDOW_SEC?
        local cur_log_size
        cur_log_size=$(wc -c < "$ITER_LOG" 2>/dev/null | tr -d ' ' || echo 0)
        if (( productive_check_baseline_size < 0 )); then
          # First check at this boundary — set baseline and skip extension
          # this tick (we need a window to measure growth).
          productive_check_baseline_size="$cur_log_size"
          productive_check_baseline_time="$now"
          say "Iter $iter_num hit soft ceiling at ${elapsed}s — measuring productivity for ${HANG_PRODUCTIVE_WINDOW_SEC}s before deciding."
        else
          local window_elapsed=$((now - productive_check_baseline_time))
          if (( window_elapsed >= HANG_PRODUCTIVE_WINDOW_SEC )); then
            local grew=$((cur_log_size - productive_check_baseline_size))
            if (( grew >= HANG_PRODUCTIVE_GROW_BYTES )); then
              should_extend=1
            else
              say "Iter $iter_num productivity check: log grew ${grew} bytes in ${window_elapsed}s — below threshold ${HANG_PRODUCTIVE_GROW_BYTES}. Treating as stuck."
            fi
          fi
        fi
      fi

      if (( should_extend == 1 )); then
        extensions_used=$((extensions_used + 1))
        local new_limit=$((current_total_limit + HANG_PRODUCTIVE_EXTEND_SEC))
        if (( new_limit > HANG_MAX_TOTAL_SEC )); then
          new_limit="$HANG_MAX_TOTAL_SEC"
        fi
        say "Iter $iter_num is productive (agent.log grew $((cur_log_size - productive_check_baseline_size)) bytes in ${HANG_PRODUCTIVE_WINDOW_SEC}s). Extending budget from ${current_total_limit}s → ${new_limit}s (extension ${extensions_used}/${HANG_MAX_EXTENSIONS}, max ${HANG_MAX_TOTAL_SEC}s)."
        current_total_limit="$new_limit"
        # Reset baseline so we re-measure at the next soft ceiling.
        productive_check_baseline_size=-1
        productive_check_baseline_time=0
      elif (( productive_check_baseline_size >= 0 && (now - productive_check_baseline_time) >= HANG_PRODUCTIVE_WINDOW_SEC )) \
           && _request_in_flight "$ITER_LOG"; then
        # REQUEST-AWARE GUARD (2026-06-07): the byte-growth check says "not
        # productive", BUT the runner log shows a model API call is still in
        # flight (a long quiet cold-start round). Killing now would murder a
        # working agent mid-call. Defer: re-arm the productivity window so we
        # measure again after the call has had a chance to return, WITHOUT
        # consuming an extension (the agent isn't over-budget on work, it's
        # just waiting on a slow model). This loops at most until the request
        # finishes or errors (then _request_in_flight goes false and the normal
        # kill path applies), so it can't spin forever.
        say "Iter $iter_num: productivity window low on bytes, but a model API call is IN FLIGHT — deferring kill (not a stall, just a slow/cold model round)."
        productive_check_baseline_size=-1
        productive_check_baseline_time=0
      elif (( productive_check_baseline_size >= 0 && (now - productive_check_baseline_time) >= HANG_PRODUCTIVE_WINDOW_SEC )); then
        # Window elapsed but productivity threshold not met → kill.
        warn "Iter $iter_num exceeded budget at ${elapsed}s (limit ${current_total_limit}s, extensions used ${extensions_used}/${HANG_MAX_EXTENSIONS}) and is NOT productive. Killing."
        kill -TERM "$agent_pid" 2>/dev/null || true
        sleep 2
        kill -KILL "$agent_pid" 2>/dev/null || true
        ITER_HUNG=1
        ITER_HUNG_REASON="total_timeout"
        break
      fi
      # else: still measuring the productivity window — let the loop continue.
    fi

    # Log-stall detection.
    local cur_size
    cur_size=$(wc -c < "$ITER_LOG" 2>/dev/null | tr -d ' ' || echo 0)
    if [[ "$cur_size" -gt "$last_size" ]]; then
      last_size="$cur_size"
      last_change_time="$now"
    else
      local stall=$((now - last_change_time))
      # REQUEST-AWARE GUARD (2026-06-07): don't count a silent in-flight model
      # call as a stall. A cold/slow round can be quiet for 30-200s; the python
      # runners emit a heartbeat to avoid this, but for runner kinds that don't
      # (claude-tmux / openhands) — or if a heartbeat thread died — re-arm the
      # stall timer while a request is in flight so we never kill mid-call.
      if (( stall > HANG_STALL_SEC )) && _request_in_flight "$ITER_LOG"; then
        say "Iter $iter_num: ${stall}s without log growth, but a model API call is IN FLIGHT — not a stall, re-arming stall timer."
        last_change_time="$now"
        stall=0
      fi
      if (( stall > HANG_STALL_SEC )); then
        # Check whether output looks like an interactive prompt ("?", "Choose", etc.) — heuristic.
        local tail_chunk
        tail_chunk="$(tail -c 4000 "$ITER_LOG" 2>/dev/null || true)"
        if echo "$tail_chunk" | grep -qiE '\?|please confirm|y/n|\(yes/no\)|choose one|which option'; then
          warn "Iter $iter_num appears to be waiting on a question (no log growth $stall s). Killing for oracle handoff."
          ITER_HUNG_REASON="interactive_prompt"
        else
          warn "Iter $iter_num stalled $stall s with no log growth. Killing."
          ITER_HUNG_REASON="log_stall"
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
  #   2. If hung: synthesize a question file and return ${PFX_UC}_QUESTION.
  #   3. UNKNOWN otherwise.
  local marker
  marker="$(grep -oE '(RALPH|HOMER)_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)' "$ITER_LOG" | tail -1 || true)"
  # Normalize whatever prefix the agent printed to THIS install's prefix so
  # every downstream comparison can stay literal ${PFX_UC}_...
  [[ -n "$marker" ]] && marker="${PFX_UC}_${marker#*_}"

  if [[ -z "$marker" && "$ITER_HUNG" -eq 1 ]]; then
    # Synthesize a question file so the oracle can handle it.
    ensure_questions_dirs
    local q_file="$QUESTIONS_DIR/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter_num}-hung.md"
    local first_unchecked
    first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"

    # Repeat-pattern detector: count how many of the LAST 3 iters also hung
    # on the same first-unchecked task. If ≥ 2, the agent is stuck in a spiral
    # (typically because the task is too big for one iter — e.g. a long SCP /
    # Docker build / massive test run keeps exceeding total-timeout). The
    # oracle needs to know this so it suggests chunking, not "retry same task".
    local repeat_count=0
    local repeat_iters=""
    local i prev_marker prev_q_task
    for i in $((iter_num - 1)) $((iter_num - 2)) $((iter_num - 3)); do
      (( i < 1 )) && continue
      local prev_dir="$LOG_DIR/iter-$(printf '%03d' "$i")"
      local prev_marker_file="$prev_dir/exit_marker.txt"
      [[ -f "$prev_marker_file" ]] || continue
      prev_marker="$(cat "$prev_marker_file" 2>/dev/null || true)"
      [[ "$prev_marker" != "${PFX_UC}_QUESTION" ]] && continue
      # Find the question file synthesized by that iter and check its task line.
      local prev_q
      prev_q="$(ls "$QUESTIONS_DIR/pending/Q-"*"iter${i}-hung.md" "$QUESTIONS_DIR/answered/Q-"*"iter${i}-hung.md" 2>/dev/null | head -1)"
      [[ -z "$prev_q" || ! -f "$prev_q" ]] && continue
      prev_q_task="$(awk '/^task:/{sub(/^task:[[:space:]]*/, ""); print; exit}' "$prev_q" 2>/dev/null || true)"
      # Match if both questions point at the same first-unchecked tracker line.
      if [[ -n "$prev_q_task" && -n "$first_unchecked" ]] && \
         echo "$first_unchecked" | grep -qF -- "$(echo "$prev_q_task" | head -c 60)"; then
        repeat_count=$((repeat_count + 1))
        repeat_iters="$repeat_iters $i"
      fi
    done

    # Distinct templates per hang reason. Three categories:
    #   - total_timeout: agent was actively working; ran out of wall-clock budget.
    #   - interactive_prompt: agent stopped emitting and tail looked like a Q.
    #   - log_stall:      no output for HANG_STALL_SEC seconds, no Q-shape; true hang.
    local hang_reason="${ITER_HUNG_REASON:-log_stall}"
    local hang_headline hang_diagnosis hang_options hang_default
    case "$hang_reason" in
      total_timeout)
        # Smart-extension (2026-05-22): if we got here AND extensions were
        # used, the agent was given grace and STILL didn't finish/become
        # productive — that's a stronger signal of "this work is too big"
        # than the original hard kill at HANG_TIMEOUT_SEC was.
        local ext_note=""
        if (( extensions_used > 0 )); then
          ext_note=" The watchdog already granted ${extensions_used}/${HANG_MAX_EXTENSIONS} productivity-based extensions (budget grew from ${HANG_TIMEOUT_SEC}s to ${current_total_limit}s) before killing, so this is genuinely a too-big-for-one-iter task, not a config-tuning issue."
        else
          ext_note=" No productivity extensions were granted — the agent.log stopped growing fast enough at the soft ceiling. This was either a stuck-but-actively-thinking model or a task that genuinely needs chunking."
        fi
        hang_headline="Iteration $iter_num was KILLED at ${current_total_limit}s (hard cap; soft ceiling was HANG_TIMEOUT_SEC=$HANG_TIMEOUT_SEC).${ext_note} Final log size was $last_size bytes; check it before assuming the agent was stuck."
        hang_diagnosis="This is NOT a classic 'agent stuck waiting' hang. The most common causes are: (a) the task involves a long-running operation that simply doesn't fit in $current_total_limit seconds even after extensions (large SCP / SSH file transfer over slow link, big Docker image build, long test suite, multi-GB tar/extract); (b) the agent took a wrong-but-busy path (e.g. retrying a failing command in a loop) — check agent.log tail to distinguish. Restarting the same task without changing strategy will almost certainly fail the same way."
        hang_options="1. **CHUNK the task** — split the tracker line into N sub-steps (e.g. STEP A / STEP B / STEP C) so each iter does ONE step within budget. This is the right answer when the work itself is too big for one iter (long SCP, big build, etc.). Edit tracker.md to insert the sub-tasks before the existing line, then resume — the next iter picks up STEP A.\n2. **INCREASE the budget** — temporarily raise \`loop.hang_timeout_seconds\` AND \`runner.claude_total_timeout_sec\` in \`.${PFX}/config.json\` for the next few iters (e.g. 3600 instead of 1800). Use this when the work genuinely needs to be atomic (a database migration that must not be interrupted).\n3. **CHECK FOR PARTIAL PROGRESS** — the agent may have actually completed the meaningful work but ran out of time before writing the marker. Inspect: did the SCP / build / migration complete on the remote side? If yes, you can manually check the tracker box and skip ahead.\n4. **GUARDRAIL the strategy** — if the agent kept retrying a failing operation (e.g. SCP failing then re-running), append a guardrail lesson about what to do differently."
        hang_default="Option 1 (chunk) — almost always the right call for a total-timeout. Restarting the same atomic step is the wrong move; the oracle's job is to recognise the work is too big and split it."
        ;;
      interactive_prompt)
        hang_headline="Iteration $iter_num stalled for $HANG_STALL_SEC s and the log tail contained question-shaped text (?, 'choose', 'y/n', etc.). The agent is most likely waiting on an interactive prompt that the autonomous runner cannot answer."
        hang_diagnosis="The agent invoked a tool (or external command) that expects interactive input. Common culprits: \`sudo\` without NOPASSWD, an SSH host-key prompt, \`git commit\` without \`-m\`, a CLI tool's confirmation, or a test runner asking 'continue?'."
        hang_options="1. Resume the SAME task with an explicit instruction in the prompt to NEVER use interactive commands (always pass -y/--yes, use heredocs, set NOPASSWD, etc.).\n2. Append a guardrail lesson identifying the specific tool that prompted, so the agent avoids it next time.\n3. Skip the task and add it back to the tracker with explicit 'avoid <tool>' guidance."
        hang_default="Option 1 — restart with an interactivity guardrail in the prompt."
        ;;
      log_stall|*)
        hang_headline="Iteration $iter_num stalled for $HANG_STALL_SEC s without producing any new log output. This is a classic hang — the agent is stuck (deadlocked tool call, infinite spin, or model issue)."
        hang_diagnosis="The pane / log went completely silent for $HANG_STALL_SEC seconds. The agent isn't making progress and isn't asking a question. Most likely: a tool call hung (e.g. an HTTP request with no timeout), a model rate-limit silently retrying, or the Claude TUI crashed."
        hang_options="1. Resume the SAME task with a stricter, more decisive prompt that forbids any waiting/clarification (recommended if the log shows the agent was making progress before stalling).\n2. Skip to the NEXT tracker task and revisit this one later (recommended if the task seems blocked on something only a human can do).\n3. Append a guardrail lesson 'do not call <tool that hung> for this task type' and move on."
        hang_default="Option 1 — restart the same task with a fresh context. Most hangs are recoverable."
        ;;
    esac

    # Build the repeat-pattern warning (if any). This is the most important
    # signal we can give the oracle — same task hanging multiple times means
    # the work doesn't fit a single iter, no matter how many times we retry.
    local repeat_block=""
    if (( repeat_count >= 2 )); then
      repeat_block="

## 🚨 REPEAT-PATTERN ALERT

The last $((repeat_count + 1)) iters (this one + iters$repeat_iters) ALL hung on the same task line. The agent is in a spiral. **Do NOT pick \"restart same task\" again — that's been tried and failed $repeat_count time(s).** The right move is almost certainly Option 1 (chunk the work) or Option 3 (check whether the partial work actually completed and check the box manually). If neither applies, escalate as \`severity: user_blocking\` and stop the loop."
    fi

    cat > "$q_file" <<EOF
---
iter: $iter_num
task: ${first_unchecked:-"(unknown — tracker was empty when hang detected)"}
asked_at: $(timestamp)
severity: blocking
synthesized_by: hang_detector
hang_reason: $hang_reason
repeat_count: $repeat_count
---
# Question

$hang_headline

## Diagnosis

$hang_diagnosis

## Context

Last 100 lines of agent.log are in: $ITER_LOG
Total log size at kill: $last_size bytes.
Hang reason: \`$hang_reason\`
$repeat_block

## Options I considered

$hang_options

## My default guess (if forced)

$hang_default
EOF
    say "Hang detected ($hang_reason); synthesized question file: $q_file"
    [[ "$repeat_count" -ge 2 ]] && warn "  REPEAT-PATTERN: this task has hung $((repeat_count + 1)) times in a row — oracle should chunk, not retry."
    marker="${PFX_UC}_QUESTION"
  fi

  [[ -z "$marker" ]] && marker="${PFX_UC}_UNKNOWN"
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

# Same-task hang tracking (added 2026-05-26 after the genesisind 7-iter
# loop-on-same-task incident). When the first unchecked tracker line is
# the SAME between two consecutive failed iters, that's a much stronger
# "stuck on one thing" signal than `consecutive_failures` (which counts
# any failure). At threshold (SAME_TASK_HANG_LIMIT), auto-escalate
# directly to the oracle synthesised-question path WITHOUT waiting for
# MAX_CONSECUTIVE_FAILURES — a same-task hang twice is genuinely stuck;
# any third attempt is wasted budget.
prev_first_unchecked=""
same_task_hang_count=0
SAME_TASK_HANG_LIMIT="$(json_get "$CONFIG" loop.same_task_hang_limit 2>/dev/null)"
[[ "$SAME_TASK_HANG_LIMIT" =~ ^[0-9]+$ ]] || SAME_TASK_HANG_LIMIT=2

# --- Loop-level Oracle Prime rescue state (2026-06-02) ---
# PRIME_ITER_REASON: when non-empty, the NEXT iter runs with the Prime model as
#   the worker (see run_one_iter). Cleared after that iter completes.
# prime_rescue_attempted_for: the task text Prime was last dispatched to rescue,
#   so we try Prime at most ONCE per stuck task (no Prime-on-Prime spiral). If
#   Prime also fails the same task, we fall through to the normal auto-skip.
# LOOP_PRIME_FAIL_LIMIT: how many same-task hangs/failures before Prime is
#   dispatched. Default = SAME_TASK_HANG_LIMIT (try Prime right before we'd
#   otherwise auto-skip), configurable via oracle_prime.loop_fail_limit.
PRIME_ITER_REASON=""
prime_rescue_attempted_for=""
LOOP_PRIME_FAIL_LIMIT="$(json_get "$CONFIG" oracle_prime.loop_fail_limit 2>/dev/null)"
[[ "$LOOP_PRIME_FAIL_LIMIT" =~ ^[0-9]+$ ]] || LOOP_PRIME_FAIL_LIMIT="$SAME_TASK_HANG_LIMIT"

# Resume iter numbering across restarts.
# If we're resuming a previously-crashed loop, pick up where it left off so we don't
# clobber the iter-NNN/ audit trail of completed work. The watchdog (Patch 5) hits
# this code path automatically; manual restarts via ${PFX}_run.sh too.
#
# Source of truth: max(state.json.current_iter, highest iter-NNN dir on disk).
# Both are checked because state.json could be ahead if a crash truncated logs,
# or behind if dirs were created without state being persisted.
iter=0
# State.current_iter from state.json — bash arithmetic needs decimal interpretation
# because '025' parses as octal=21 otherwise.
if [[ -f "$STATE" ]]; then
  state_iter="$(json_get "$STATE" current_iter 2>/dev/null || echo 0)"
  if [[ "$state_iter" =~ ^[0-9]+$ ]]; then
    state_iter_decimal=$((10#$state_iter))
    if (( state_iter_decimal > iter )); then iter=$state_iter_decimal; fi
  fi
fi
# Highest iter-NNN dir on disk wins if greater. Sort numerically via the leading-zero-stripped
# form to avoid bash octal weirdness on the comparison.
if [[ -d "$LOG_DIR" ]]; then
  highest_dir="$(ls "$LOG_DIR" 2>/dev/null \
                  | grep -E '^iter-[0-9]+$' \
                  | sed 's/^iter-0*\([0-9]\)/\1/' \
                  | sort -n \
                  | tail -1)"
  if [[ "$highest_dir" =~ ^[0-9]+$ ]] && (( highest_dir > iter )); then
    iter=$highest_dir
  fi
fi
if (( iter > 0 )); then
  say "Resuming iter numbering from $iter (next iter will be $((iter + 1)))"

  # ORPHAN-QUESTION CLEANUP ON RESUME (2026-06-04 fix)
  # --------------------------------------------------
  # When a loop is paused and later resumed, any *-hung / *-stuck / *-blocked
  # questions left in questions/pending/ from the PRIOR run are stale: the loop
  # has moved on and will not re-ask them. If they linger, the oracle's
  # "answer the pending question" logic can pick the wrong (oldest stale) file
  # instead of the live one the loop is actually pausing on. This caused a
  # real mismatch (iter 58 scope-fence question vs an iter-28-era stale answer).
  # Archive orphans to questions/stale/ so only live questions remain in pending/.
  _PENDING_DIR=".${PFX}/questions/pending"
  _STALE_DIR=".${PFX}/questions/stale"
  if [[ -d "$_PENDING_DIR" ]]; then
    _orphans="$(ls -1 "$_PENDING_DIR"/Q-*-iter*-hung.md \
                       "$_PENDING_DIR"/Q-*-iter*-stuck.md \
                       "$_PENDING_DIR"/Q-*-iter*-blocked.md 2>/dev/null || true)"
    if [[ -n "$_orphans" ]]; then
      mkdir -p "$_STALE_DIR"
      _n=0
      while IFS= read -r _oq; do
        [[ -f "$_oq" ]] || continue
        mv "$_oq" "$_STALE_DIR/" 2>/dev/null && _n=$((_n + 1))
      done <<< "$_orphans"
      (( _n > 0 )) && say "Archived $_n stale pending question(s) from a prior run → $_STALE_DIR (kept any live questions)."
    fi
  fi
fi

say "Background loop started (pid $$)"

# DRIVER CRASH GUARD
# ------------------
# History (2026-05-21): both genesisind and OpenHandApp Homer loops crashed when
# `_loop_inner.sh` tried to write a hang-question into `.${PFX}/questions/pending/`
# but the directory had been deleted (likely by git pull --rebase during auto-git-sync,
# since git doesn't track empty dirs). The heredoc write failed with "No such file or
# directory" and downstream logic (ls of the missing dir, oracle call with no input)
# tripped further failures, eventually killing the driver. Net: 24/31 + 17/42 tasks
# done, both loops dead overnight at the same line.
#
# Defence layers (in order of robustness):
#   1. ensure_questions_dirs() called before every question-file write (done above).
#   2. SIGINT/SIGTERM trap below preserves state.json before exiting so restart picks
#      up cleanly. SIGKILL bypasses traps — recoverable only via the watchdog.
#   3. The main loop catches ANY error inside iter dispatch via `iter_safe_body || true`
#      so no single bash failure can kill the driver. Failures bump
#      consecutive_failures and trip MAX_CONSECUTIVE_FAILURES (default 5) if persistent.r
#
# Result: the driver itself can only die from SIGKILL, OOM, or kernel-level events.
# No bash error inside iter handling can kill it again. For SIGKILL-class deaths
# the homer-watchdog launchd job (~/Library/LaunchAgents/com.bigsms.${PFX}-watchdog.plist)
# detects the dead PID and revives the loop within 60s.

trap 'on_driver_signal SIGINT' INT
trap 'on_driver_signal SIGTERM' TERM
trap 'on_driver_exit' EXIT
on_driver_signal() {
  warn "Received $1. Marking loop as stopped and exiting cleanly."
  json_set "$STATE" "status" "stopped" 2>/dev/null || true
  json_set "$STATE" "stop_requested" "true" 2>/dev/null || true
  exit 0
}
# ──────────────────────────────────────────────────────────────────────────────
# COMPLETION VERIFIER — single entry point (2026-06-10 hardening, Homer parity).
# ──────────────────────────────────────────────────────────────────────────────
# Every "the loop is finished" path routes through here so the final Oracle-Prime
# PRD verification can never be silently skipped (it used to be skipped on the
# RALPH_ALL_DONE marker path, and on any crash near the completion boundary).
# Echoes the verifier rc on stdout: 0=approved/disabled/no-op, 10=REOPEN, other=
# treated as approved (fail-open). Sets _VERIFY_RAN=1 for the EXIT-trap fallback.
_VERIFY_RAN=0
_TRACKER_COMPLETE_SEEN=0
run_completion_verifier() {
  # Sets the GLOBAL _VC_RC to the verifier's rc. IMPORTANT: we do NOT capture the
  # verifier via command substitution — _verify_complete.sh writes human-readable
  # status to stdout (_vc_say), which must flow to the terminal exactly as before;
  # capturing it would corrupt the rc. Callers run `run_completion_verifier` then
  # read `$_VC_RC` (never `_vc_rc="$(run_completion_verifier)"`).
  _VERIFY_RAN=1
  if [[ -f "$SCRIPT_DIR/_verify_complete.sh" ]]; then
    PROJECT_ROOT="$PROJECT_ROOT" CONFIG="$CONFIG" STATE="$STATE" \
    TRACKER="$TRACKER" LOG_DIR="$LOG_DIR" SCRIPT_DIR="$SCRIPT_DIR" \
    PFX="$PFX" PFX_UC="$PFX_UC" \
      bash "$SCRIPT_DIR/_verify_complete.sh"
    _VC_RC=$?
  else
    _VC_RC=0
  fi
}

on_driver_exit() {
  # LAST-RESORT VERIFIER FALLBACK (2026-06-10): if the loop dies while the tracker
  # is fully complete but the completion verifier never ran (e.g. a bash error
  # crashed the loop at the completion boundary), run it now from the trap so a
  # finished PRD still gets its final check. Guarded to run AT MOST once, only
  # when it genuinely didn't run on the normal path. Best-effort; never blocks
  # lock release or changes the exit code.
  if [[ "${_TRACKER_COMPLETE_SEEN:-0}" -eq 1 && "${_VERIFY_RAN:-0}" -eq 0 ]]; then
    warn "Loop exiting with tracker complete but verifier never ran — running final verification from EXIT trap (safety net)." 2>/dev/null || true
    ( run_completion_verifier ) >/dev/null 2>&1 || true
  fi
  # Always release the project-scoped lock so the next ${PFX}_run.sh (or the
  # watchdog) can re-acquire without warning. This runs even on bash errors.
  rm -f ".${PFX}/loop.lock" 2>/dev/null || true
}

while (( iter < MAX_ITER )); do
  iter=$((iter + 1))

  if [[ -f "$STOP_FILE" ]]; then
    say "STOP file detected. Exiting cleanly."
    json_set "$STATE" "status" "stopped"
    rm -f "$STOP_FILE"
    break
  fi

  # Refresh config-driven tunables so live edits to .${PFX}/config.json
  # (including network knobs) take effect at the top of every iter.
  refresh_hang_tunables

  # NETWORK PREFLIGHT — block here if API is unreachable. Indefinite wait;
  # only STOP file or external kill ends it. Iter counter is NOT bumped
  # while waiting (we already incremented above, but we'll roll it back
  # if we have to wait — see _wait_for_api STOP handling).
  if ! _api_reachable; then
    if ! _wait_for_api; then
      # _wait_for_api returned 1 = STOP requested mid-wait. Honor it.
      rm -f "$STOP_FILE"
      break
    fi
  fi

  read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
  if (( unchecked == 0 )); then
    # Mark tracker-complete so the EXIT-trap safety net knows a finished PRD needs
    # (or already got) its final verification.
    _TRACKER_COMPLETE_SEEN=1
    # POST-LOOP REQUIREMENTS-VERIFICATION GATE (2026-06-07) — before declaring
    # the loop complete, optionally ask the oracle to confirm the ACTUAL code
    # satisfies the PRD. If it finds unmet requirements it appends new tracker
    # tasks and we keep looping; otherwise we exit clean. Engine-agnostic
    # (reuses ${PFX}_answer_question.sh). Inert unless loop.verify_on_complete
    # is true in config.json, so existing loops are unchanged. Fail-open: any
    # error inside the verifier returns 0 so we never trap a finished loop.
    # Routed through run_completion_verifier (2026-06-10) so the ALL_DONE path and
    # the EXIT-trap fallback share the same call site.
    if [[ -f "$SCRIPT_DIR/_verify_complete.sh" ]]; then
      run_completion_verifier
      if (( _VC_RC == 10 )); then
        # REOPEN — verifier appended new tasks to the tracker. Loop again.
        # Drive the next (fix) iter onto the strong Oracle Prime model instead of
        # the cheap worker: the worker already produced code the fresh-context
        # oracle judged INCOMPLETE, so re-running the SAME cheap worker tends to
        # reproduce the same gap. Prime (a >= worker model) reviews+fixes it
        # directly — the "Prime fixes the finished work rather than relaunching
        # the weak agent" behaviour (Homer parity, 2026-06-09). If Prime is
        # DISABLED, PRIME_ITER_REASON stays unset and the weak worker retries
        # (old behaviour) — so this is a no-op for loops without Prime.
        if [[ "${PRIME_ENABLED:-0}" -eq 1 ]]; then
          PRIME_ITER_REASON="verify_reopen: the post-loop requirements review (fresh-context oracle) compared the PRD against the real git diff and found unmet/partially-met requirements, re-opened as new tracker tasks. The cheap worker's output did NOT fully satisfy the spec. Review the re-opened tasks AND the existing code, diagnose what was missed, and genuinely complete the requirements (do not just re-stub)."
          say "Post-loop verification REOPENED the task list — next (fix) iter runs on Oracle Prime; continuing loop."
        else
          say "Post-loop verification REOPENED the task list — continuing loop (Prime disabled; cheap worker retries)."
        fi
        continue
      fi
    fi
    say "All tracker tasks complete ($checked done). Exiting."
    json_set "$STATE" "status" "completed"
    json_set "$STATE" "completed_tasks" "$checked"
    break
  fi

  say "Iter $iter / $MAX_ITER — tasks: $unchecked unchecked, $checked done"
  json_set "$STATE" "current_iter" "$iter"
  json_set "$STATE" "last_iter_at" "\"$(timestamp)\""

  # Run iter inside an error-tolerant context. If run_one_iter itself bash-errors
  # (e.g. missing dir, write failure), we record a synthetic UNKNOWN marker and
  # continue rather than letting the bash error kill the driver.
  ITER_MARKER=""
  if ! run_one_iter "$iter"; then
    warn "  ⚠ run_one_iter returned non-zero for iter $iter — treating as ${PFX_UC}_UNKNOWN, continuing."
    ITER_MARKER="${ITER_MARKER:-${PFX_UC}_UNKNOWN}"
  fi
  # Force a marker if run_one_iter completed but left ITER_MARKER unset.
  : "${ITER_MARKER:=${PFX_UC}_UNKNOWN}"
  json_set "$STATE" "total_iters_run" "$iter" 2>/dev/null || true

  # POST-ITER NETWORK CHECK — if the iter exited unrecognized AND its log
  # has API-error fingerprints, the agent died because of a mid-iter network
  # drop. Reclassify as ${PFX_UC}_API_OFFLINE so we don't count it as a failure.
  if [[ "$ITER_MARKER" == "${PFX_UC}_UNKNOWN" ]] && _iter_log_indicates_api_offline "$ITER_LOG"; then
    warn "  ⚠ iter $iter exit log shows API-error pattern — reclassifying ${PFX_UC}_UNKNOWN → ${PFX_UC}_API_OFFLINE."
    ITER_MARKER="${PFX_UC}_API_OFFLINE"
    echo "$ITER_MARKER" > "$LOG_DIR/iter-$(printf '%03d' "$iter")/exit_marker.txt"
  fi

  # POST-ITER QUOTA CHECK (2026-05-25) — Claude Max session-limit detection.
  # Iters that hit the user's Claude Max subscription quota window manifest
  # as idle_stall (pane goes unchanged because Claude can't reason) or as
  # ${PFX_UC}_QUESTION (the hang-detector synthesized a question file from the
  # idle stall). Both are wrong classifications — the work didn't fail, it's
  # just waiting for the quota window to reset. We reclassify to
  # ${PFX_UC}_API_OFFLINE so it doesn't count against consecutive_failures, and
  # also dismiss any auto-synthesized question file the hang-detector wrote
  # so the oracle isn't asked to answer a non-question.
  #
  # Bumps state.json.quota_blocks_observed so the progress report can
  # surface "loop hit quota N times this run". See
  # ~/.cursor/skills/${PFX}/docs/${PFX_UC}_QUOTA_AWARE_WATCHDOG.md for design.
  if [[ "$ITER_MARKER" != "${PFX_UC}_ITER_OK" \
        && "$ITER_MARKER" != "${PFX_UC}_ALL_DONE" \
        && "$ITER_MARKER" != "${PFX_UC}_API_OFFLINE" ]] \
     && _iter_log_indicates_quota_blocked "$ITER_LOG"; then
    quota_hint="$(_iter_log_quota_reset_hint "$ITER_LOG")"
    warn "  ⚠ iter $iter exit log shows Claude-Max session-limit pattern — reclassifying $ITER_MARKER → ${PFX_UC}_API_OFFLINE."
    [[ -n "$quota_hint" ]] && warn "     Quota hint: resets $quota_hint"

    # ----- Forensic logging (2026-05-25) -----
    # Capture EXACTLY which lines + which regex pass triggered the
    # reclassification. This is your audit trail if a false positive ever
    # fires — read the dump and you'll see (a) which Pass matched (A =
    # verbatim TUI string, B = HTTP-code + error-envelope combo) and
    # (b) the actual matching lines from agent.log's tail. If a false
    # positive is confirmed, add the offending case to
    # ~/.cursor/skills/homer/tests/quota_regex_test.sh and tighten the
    # regex until the test passes.
    iter_dir="$LOG_DIR/iter-$(printf '%03d' "$iter")"
    mkdir -p "$iter_dir"
    forensic_file="$iter_dir/quota_detection.log"
    {
      echo "# Quota-detection forensic dump"
      echo "# Timestamp: $(timestamp)"
      echo "# Iter: $iter"
      echo "# Original marker (before reclassify): $ITER_MARKER"
      echo "# Parsed reset hint: ${quota_hint:-(none)}"
      echo "# Agent log: $ITER_LOG ($(wc -c < "$ITER_LOG" 2>/dev/null || echo 0) bytes)"
      echo ""
      _qtail="$(tail -n 80 "$ITER_LOG" 2>/dev/null || true)"
      echo "## Pass A matches (verbatim Claude TUI strings):"
      _passA="$(echo "$_qtail" | grep -nE 'hit your session limit|session limit · resets|/usage-credits to finish|Claude is currently overloaded' || true)"
      if [[ -n "$_passA" ]]; then
        echo "$_passA"
      else
        echo "(no Pass-A matches — Pass B must have fired)"
      fi
      echo ""
      echo "## Pass B anchor matches (runtime error envelope):"
      echo "$_qtail" | grep -nE '^\s*(API Error|anthropic\.[A-Za-z]+Error|[A-Z][a-zA-Z]+Error|Error|Exception):|^\s*HTTP/[0-9.]+[[:space:]]+[0-9]{3}|^\s*\{[[:space:]]*"(type|error|status_code)"[[:space:]]*:|"type"[[:space:]]*:[[:space:]]*"error"|"type"[[:space:]]*:[[:space:]]*"(rate_limit|authentication|overloaded|permission)_error"' || echo "(no anchor matches)"
      echo ""
      echo "## Pass B keyword matches (quota-shaped phrases):"
      echo "$_qtail" | grep -niE '\b(401|403|429|529)\b|usage limit reached|rate[ _-]?limit[^[:alnum:]]{0,40}(exceeded|hit|reached)|quota.{0,30}(exceeded|exhausted|reached)|credits?.{0,30}(exhausted|depleted|out|low)|too[ _-]many[ _-]requests|authentication[ _-]?(error|failed)|invalid[ _-]?api[ _-]?key|insufficient_quota|tokens?[ _-]remaining[[:space:]]*:[[:space:]]*0' || echo "(no keyword matches)"
      echo ""
      echo "## Full last-80-line tail context (the actual text the matcher saw):"
      echo "----- BEGIN TAIL -----"
      echo "$_qtail"
      echo "----- END TAIL -----"
      echo ""
      echo "## If this was a FALSE POSITIVE:"
      echo "# 1. Add a regression test case to ~/.cursor/skills/homer/tests/quota_regex_test.sh"
      echo "#    using the tail above (or a minimal repro of it) with expected=PASS."
      echo "# 2. Re-run: bash ~/.cursor/skills/homer/tests/quota_regex_test.sh"
      echo "# 3. Tighten the regex in _iter_log_indicates_quota_blocked() until the new"
      echo "#    test passes AND all existing tests still pass."
      echo "# 4. Redeploy to Mac + WSL (the patch script in ~/.cursor/skills/${PFX}/docs/ shows how)."
    } > "$forensic_file" 2>/dev/null || warn "    (forensic dump failed to write to $forensic_file)"
    say "    Forensic dump: $forensic_file"

    # ----- (existing) auto-resolve any synthesized question file -----
    synth_q="$(ls "$QUESTIONS_DIR/pending/Q-"*"-iter${iter}-hung.md" 2>/dev/null | head -1 || true)"
    if [[ -n "$synth_q" && -f "$synth_q" ]]; then
      ensure_questions_dirs
      mv "$synth_q" "$QUESTIONS_DIR/answered/$(basename "$synth_q" .md)-quota-resolved.md" 2>/dev/null || true
      cat >> "$QUESTIONS_DIR/answered/$(basename "$synth_q" .md)-quota-resolved.md" <<EOF

---
# AUTO-RESOLVED — Claude Max quota event (not a real hang)

This question file was synthesized by the hang-detector because the iter's
pane went unchanged for HANG_STALL_SEC. Post-iter scanning detected the
quota-block fingerprint in agent.log (\`hit your session limit\` /
\`/usage-credits to finish\`), so the iter has been reclassified as
${PFX_UC}_API_OFFLINE and the loop will sleep \`loop.network.retry_interval_sec\`
seconds before retrying. No oracle action is needed.

Quota hint parsed from log: ${quota_hint:-(no reset time in log)}
EOF
      say "    Moved synthesized question $(basename "$synth_q") → answered/ (quota-resolved, no oracle action needed)."
    fi

    ITER_MARKER="${PFX_UC}_API_OFFLINE"
    echo "$ITER_MARKER" > "$iter_dir/exit_marker.txt"

    # Bump the quota counter for the progress report.
    qblocks="$(json_get "$STATE" quota_blocks_observed 2>/dev/null || echo 0)"
    [[ -z "$qblocks" || "$qblocks" == "null" ]] && qblocks=0
    qblocks=$((qblocks + 1))
    json_set "$STATE" "quota_blocks_observed" "$qblocks" 2>/dev/null || true
    json_set "$STATE" "last_quota_hint" "\"$(printf '%s' "${quota_hint:-unknown}" | sed 's/"/\\"/g' | head -c 80)\"" 2>/dev/null || true

    # Force a NET_RETRY_INTERVAL_SEC sleep BEFORE we let the iter counter
    # roll back. Otherwise we'd just spawn another Claude session
    # immediately and hit the same quota window. The standard
    # ${PFX_UC}_API_OFFLINE path below also calls _wait_for_api on the next
    # iter top, but _api_reachable returns true (network is up — quota is
    # an application-layer issue), so we'd skip that probe. This forced
    # sleep gives the quota window time to advance.
    say "    Sleeping ${NET_RETRY_INTERVAL_SEC}s before retry (quota window backoff)."
    # Honor STOP file during the sleep.
    _slept=0
    while (( _slept < NET_RETRY_INTERVAL_SEC )); do
      if [[ -f "$STOP_FILE" ]]; then
        warn "    STOP detected during quota backoff. Exiting wait."
        break
      fi
      sleep 5
      _slept=$((_slept + 5))
    done
  fi

  # Capture the first-unchecked tracker line BEFORE dispatching the iter
  # outcome. We compare against prev_first_unchecked below to detect
  # "stuck on the same task across iters" (added 2026-05-26).
  current_first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" 2>/dev/null | head -1 | sed 's/^[0-9]*://' || true)"

  # Loop-level Prime is a ONE-ITER override. Whatever just ran (Prime rescue or
  # normal worker), clear PRIME_ITER_REASON now so the NEXT iter defaults back
  # to the cheap worker. The Prime-gate below re-sets it only if the same task
  # is still stuck AND Prime hasn't already had its single shot at it.
  # We remember if THIS iter was a Prime rescue so the outcome handlers can log it.
  if [[ -n "${PRIME_ITER_REASON:-}" ]]; then
    LAST_ITER_WAS_PRIME=1
    say "  ⭐ Prime rescue iter $iter complete — control returns to the cheap worker next iter."
  else
    LAST_ITER_WAS_PRIME=0
  fi
  PRIME_ITER_REASON=""

  case "$ITER_MARKER" in
    ${PFX_UC}_ITER_OK)
      consecutive_failures=0
      json_set "$STATE" "consecutive_failures" "0"
      same_task_hang_count=0
      prev_first_unchecked=""
      read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
      json_set "$STATE" "completed_tasks" "$checked"
      say "  ✓ iter $iter OK ($checked / $((unchecked + checked)) tasks done)"
      # ----- Safety-net auto-commit (2026-05-25) -----
      # The prompt tells the agent "One commit per iter" but agents sometimes
      # forget (especially after big multi-file edits). If the working tree is
      # dirty after a successful iter, sweep it up under a clear "homer(auto)"
      # commit message so nothing accumulates uncommitted. User explicitly
      # asked for this — they handle pushes manually but want every iter's
      # work safely committed to the homer branch.
      if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then
        warn "  ⚠ iter $iter ended with uncommitted changes — auto-sweeping"
        # Identify the just-completed task line for a meaningful message.
        # CRITICAL: every variable here MUST be defaulted with ${VAR:-} or
        # explicitly initialized BEFORE any reference, because the loop runs
        # under `set -u` (nounset). The 2026-05-26 incident: an
        # in-memory driver where one of these vars was unset crashed the
        # WHOLE driver after "All tracker tasks complete" — preventing
        # queue auto-advance. Defense-in-depth: pre-init + default-empty
        # everywhere we read.
        # (Top-level loop body, not a function — `local` is illegal here.
        # Pre-init via assignment is the equivalent defense.)
        _ac_task=""
        _ac_msg=""
        _ac_task="$(grep -m 1 -E '^\s*-\s*\[x\]' "$TRACKER" 2>/dev/null | head -1 | sed 's/^[[:space:]]*-[[:space:]]*\[x\][[:space:]]*//' | head -c 80 || echo "")"
        _ac_msg="${PFX}(auto-iter-$(printf '%03d' "${iter:-0}")): sweep uncommitted changes"
        if [[ -n "${_ac_task:-}" ]]; then
          _ac_msg="${_ac_msg} — ${_ac_task}"
        fi
        # Use `|| true` everywhere so a single git error doesn't kill the
        # driver under pipefail.
        git add -A 2>&1 | head -3 || true
        if git -c user.email=${PFX}@local -c user.name=${PFX} commit -q -m "${_ac_msg}" 2>&1 | head -3; then
          say "    auto-committed: ${_ac_msg}"
        else
          warn "    auto-commit FAILED — manual inspection needed for iter ${iter:-?}"
        fi
      fi
      ;;
    ${PFX_UC}_API_OFFLINE)
      # Iter died because the network dropped mid-run. NOT the agent's fault.
      # Do NOT bump consecutive_failures. Do NOT count this iter against
      # MAX_ITER either — roll back the counter so the next loop pass tries
      # this same iter# again after the network is back.
      warn "  ⚠ iter $iter ran against an unreachable API. Not counting as a failure; will retry after network probe."
      iter=$((iter - 1))
      json_set "$STATE" "total_iters_run" "$iter"
      # Top of the next loop iteration will call _wait_for_api before spawning
      # the next agent, so we don't burn cycles here.
      ;;
    ${PFX_UC}_ITER_FAIL)
      consecutive_failures=$((consecutive_failures + 1))
      json_set "$STATE" "consecutive_failures" "$consecutive_failures"
      warn "  ✗ iter $iter FAILED ($consecutive_failures / $MAX_CONSECUTIVE_FAILURES)"

      # ---- LOOP-LEVEL ORACLE PRIME GATE on repeated FAILURES (2026-06-02) ----
      # Mirror of the same-task-HANG Prime gate, but for the FAIL path: the
      # cheap worker ran to completion but failed (tests/lint red) on the same
      # task repeatedly. At LOOP_PRIME_FAIL_LIMIT consecutive fails on the SAME
      # first-unchecked task, dispatch ONE Prime rescue iter before falling
      # through to the oracle-advisory escalation. Tried once per stuck task.
      if [[ "${PRIME_ENABLED:-0}" -eq 1 \
            && -n "$current_first_unchecked" \
            && "$current_first_unchecked" != "$prime_rescue_attempted_for" \
            && $consecutive_failures -ge $LOOP_PRIME_FAIL_LIMIT ]]; then
        say "  ⭐ LOOP-LEVEL PRIME RESCUE: cheap worker FAILED this task ${consecutive_failures}× — dispatching Prime to fix it."
        say "     Task: $current_first_unchecked"
        prime_rescue_attempted_for="$current_first_unchecked"
        PRIME_ITER_REASON="The cheap worker model FAILED this task (tests/lint red, or acceptance criteria unmet) ${consecutive_failures} iterations in a row: \"$(printf '%s' "$current_first_unchecked" | head -c 200)\". Diagnose the true blocker and fix it so the task genuinely passes."
        # Don't reset consecutive_failures fully — but give Prime room: drop it
        # below the escalation threshold so the next (Prime) iter isn't itself
        # treated as the 3rd-fail oracle trigger.
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"
        iter=$((iter - 1))
        continue
      fi

      # Autonomous-mode escalation: at 3 fails on the same task, ESCALATE to the oracle
      # by synthesizing a question. The oracle can then decide to skip the task, redesign,
      # or genuinely halt. This prevents thrashing on a single broken task overnight.
      if (( consecutive_failures == 3 )); then
        say "  ! 3 consecutive failures — synthesizing question for the oracle (auto-escalation)"
        ensure_questions_dirs
        synth_q_file=".${PFX}/questions/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter}-stuck.md"
        first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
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

- Latest iter logs are in \`.${PFX}/iterations/iter-$(printf '%03d' $iter)/agent.log\`
- Most recent guardrail lessons are at the bottom of \`.${PFX}/guardrails.md\`
- Most recent journal entries are at the bottom of \`.${PFX}/journal.md\`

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
        # Pass --question explicitly so the oracle answers THIS question, not the
        # oldest pending file (orphan questions from a prior run can otherwise win).
        if bash "$SCRIPT_DIR/${PFX}_answer_question.sh" --project-root "$PROJECT_ROOT" --question "$synth_q_file" >> "$LOG_DIR/runner.log" 2>&1; then
          say "    oracle answered the stuck-task question. Immediately retrying (no wasted iter)."
          consecutive_failures=0
          json_set "$STATE" "consecutive_failures" "0"
          qcount="$(json_get "$STATE" questions_raised)"
          [[ -z "$qcount" || "$qcount" == "null" ]] && qcount=0
          qcount=$((qcount + 1))
          json_set "$STATE" "questions_raised" "$qcount"
          # Same optimization as ${PFX_UC}_QUESTION: retry immediately.
          iter=$((iter - 1))
          continue
        else
          warn "    oracle could not resolve stuck-task. Continuing — may halt at $MAX_CONSECUTIVE_FAILURES."
        fi
      elif (( consecutive_failures >= MAX_CONSECUTIVE_FAILURES )); then
        warn "Max consecutive failures even after oracle escalation. Pausing."
        json_set "$STATE" "status" "paused_max_failures"
      push_notify ralph_halted "iter $iter: consecutive failures hit the cap — loop paused" 2>/dev/null || true
        break
      fi
      ;;
    ${PFX_UC}_QUESTION)
      # NOTE: no notification is fired here. A raised question is classified
      # below into one of: testing-deferral (auto-advance, silent), oracle-
      # answerable (auto-answered, silent), or genuinely user-blocking. Only the
      # last case warrants a phone push — so the push now lives in the
      # user-blocking halt branch below (a human truly has to act). This avoids
      # the prior behaviour where EVERY question (including ones the oracle was
      # about to auto-answer) pushed "Autopilot has a question" to the phone.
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
      # Defensive: dir might be missing if it was deleted between iters by a git
      # pull that overwrote .${PFX}/. ensure_questions_dirs is idempotent and safe.
      ensure_questions_dirs
      newest_pending_q="$(ls -1t .${PFX}/questions/pending/Q-*.md 2>/dev/null | head -1 || true)"

      # Meta-fence override detector (added 2026-05-26 — see loop_body.md §13).
      # If a question is severity:blocking AND has subtype:scope_fence_override_requested,
      # it's the asker requesting authorization to widen a PRD scope fence. These
      # MUST go to the oracle (which has special-case handling per oracle.md). Do
      # NOT treat them as user_blocking even if the wording resembles one.
      _is_scope_fence_override=0
      if [[ -n "$newest_pending_q" ]] \
         && grep -qE '^subtype:[[:space:]]*scope_fence_override_requested' "$newest_pending_q"; then
        _is_scope_fence_override=1
        say "  ? iter $iter raised a SCOPE-FENCE-OVERRIDE request — routing to oracle for authorization."
        say "     Question: $newest_pending_q"
      fi

      # Testing-deferral detector (added 2026-06-04 — see loop_body.md §14).
      # A user_blocking question whose ONLY blocker is a TEST / VERIFICATION step
      # that needs human/key-safe setup (e.g. "run the LIVE probe once a real X
      # profile exists") must NOT halt the queue. The non-test work of the PRD is
      # already shipped; the test is honestly recorded as a documented deferral
      # and the loop COMPLETES so the queue auto-advances to the next PRD.
      #
      # CONSERVATIVE allowlist (kept deliberately small): a question qualifies
      # ONLY if it carries BOTH an explicit `defer_ok: true` marker AND a
      # `defer_category:` in {testing, verification, live_test, live-test, e2e,
      # probe}. The agent sets these per loop_body.md §14. No keyword guessing —
      # the marker is the contract, so the allowlist grows one explicit category
      # at a time. Anything else still halts as a genuine user_blocking blocker.
      _is_test_deferral=0
      if [[ "$_is_scope_fence_override" -eq 0 ]] \
         && [[ -n "$newest_pending_q" ]] \
         && grep -qE '^severity:[[:space:]]*user[_-]blocking' "$newest_pending_q" \
         && grep -qE '^defer_ok:[[:space:]]*true[[:space:]]*$' "$newest_pending_q" \
         && grep -qiE '^defer_category:[[:space:]]*(testing|verification|live[_-]?test|e2e|probe)[[:space:]]*$' "$newest_pending_q"; then
        _is_test_deferral=1
      fi

      if [[ "$_is_test_deferral" -eq 1 ]]; then
        # Record the deferral durably so the morning report + humans can see it,
        # then COMPLETE the PRD (queue advances). We do NOT check the tracker box
        # — the task stays unchecked & honestly documented as deferred.
        ensure_questions_dirs
        _defer_log=".${PFX}/deferrals.md"
        _defer_task="$(grep -E '^task:' "$newest_pending_q" 2>/dev/null | head -1 | sed 's/^task:[[:space:]]*//' || true)"
        {
          echo ""
          echo "## Deferred (testing) — iter $iter — $(timestamp)"
          echo "- PRD: $(json_get "$STATE" running_prd_path)"
          echo "- Task: ${_defer_task:-"(unknown)"}"
          echo "- Question file: $newest_pending_q"
          echo "- Reason: testing/verification blocker needs human/key-safe setup; non-test work shipped. Auto-advancing queue per loop_body.md §14."
        } >> "$_defer_log" 2>/dev/null || true
        # Move the question out of pending so it doesn't re-trigger next run.
        mkdir -p ".${PFX}/questions/deferred" 2>/dev/null || true
        mv "$newest_pending_q" ".${PFX}/questions/deferred/" 2>/dev/null || true
        warn "  ⤼ iter $iter raised a TESTING-DEFERRAL user_blocking question."
        warn "     Recorded in $_defer_log and COMPLETING this PRD so the queue advances."
        warn "     (Testing blockers never halt queue progression — loop_body.md §14.)"
        push_notify ralph_advanced "iter $iter deferred a testing-only blocker; advancing queue" 2>/dev/null || true
        json_set "$STATE" "status" "completed"
        json_set "$STATE" "last_deferral" "\"$_defer_task\""
        break
      fi

      if [[ "$_is_scope_fence_override" -eq 0 ]] \
         && [[ -n "$newest_pending_q" ]] \
         && grep -qE '^severity:[[:space:]]*user[_-]blocking' "$newest_pending_q"; then
        warn "  ⏸ iter $iter raised a USER-BLOCKING question. Halting loop."
        warn "     Question: $newest_pending_q"
        warn "     Resolve the blocker, then restart with: bash ~/.cursor/skills/${PFX}/scripts/${PFX}_run.sh --unlimited"
        # ONLY now do we push to the phone: the oracle cannot resolve this and a
        # human must act. ralph_halted is push-worthy (server gate + local map),
        # so this is the single notification the user gets for a question.
        _q_summary="$(grep -E '^question:' "$newest_pending_q" 2>/dev/null | head -1 | sed 's/^question:[[:space:]]*//' | cut -c1-140 || true)"
        [[ -z "$_q_summary" ]] && _q_summary="iter $iter needs your input to continue"
        push_notify ralph_halted "$_q_summary" 2>/dev/null || true
        json_set "$STATE" "status" "awaiting_human"
        json_set "$STATE" "blocked_on_question" "\"$newest_pending_q\""
        break
      fi

      # Same-task hang detection (added 2026-05-26). If this is at least
      # the SAME_TASK_HANG_LIMIT'th hang on the SAME first-unchecked
      # tracker line in a row, the oracle has already advised on it and
      # the advice hasn't worked. Bypass another oracle round-trip and
      # auto-skip the task instead — flip its checkbox to [x] with a
      # journal note that it was skipped, add a FOLLOW-UP line, dismiss
      # the synthesized question, and move on. Saves 1+ hour per stuck
      # task. The original genesisind incident burned 7 iters / 6 hours
      # on a single test file deadlock before pausing.
      if [[ -n "$current_first_unchecked" \
            && "$current_first_unchecked" == "$prev_first_unchecked" ]]; then
        same_task_hang_count=$((same_task_hang_count + 1))
      else
        same_task_hang_count=1
      fi
      prev_first_unchecked="$current_first_unchecked"

      # ---- LOOP-LEVEL ORACLE PRIME GATE (2026-06-02) ----
      # Before we give up and auto-skip, give the strong Prime model ONE shot at
      # this task. The cheap worker has now hung on the SAME task
      # LOOP_PRIME_FAIL_LIMIT times — a higher-order spiral the in-iter Prime
      # (same-tool×3 within one iter) never catches, because each iter ends
      # "cleanly" yet makes no progress. We dispatch a single Prime rescue iter
      # (Prime as the worker, from round 1) and only fall through to auto-skip
      # if Prime ALSO fails the same task. Tried at most once per stuck task.
      if [[ "${PRIME_ENABLED:-0}" -eq 1 \
            && -n "$current_first_unchecked" \
            && "$current_first_unchecked" != "$prime_rescue_attempted_for" \
            && $same_task_hang_count -ge $LOOP_PRIME_FAIL_LIMIT ]]; then
        say "  ⭐ LOOP-LEVEL PRIME RESCUE: cheap worker hung on this task ${same_task_hang_count}× — dispatching Prime to fix it."
        say "     Task: $current_first_unchecked"
        prime_rescue_attempted_for="$current_first_unchecked"
        PRIME_ITER_REASON="The cheap worker model hung/failed on this task ${same_task_hang_count} iterations in a row without making real progress: \"$(printf '%s' "$current_first_unchecked" | head -c 200)\". Diagnose the true blocker (the worker's repeated approach is wrong) and fix it."
        # Reset the hang counter so the Prime iter gets a clean slate to be
        # judged on. If Prime succeeds, ${PFX_UC}_ITER_OK clears everything. If
        # Prime fails the same task again, the counter climbs back to the
        # limit but prime_rescue_attempted_for now matches → we skip Prime and
        # fall through to auto-skip on the subsequent hang.
        same_task_hang_count=0
        # Retry the SAME iter number with Prime as the worker (no wasted iter#).
        iter=$((iter - 1))
        # Dismiss any synthesized stuck question so the journal stays clean.
        continue
      fi
      # If Prime already had its shot at this exact task and we're back here,
      # clear PRIME_ITER_REASON so we don't keep running Prime iters forever.
      PRIME_ITER_REASON=""

      # Auto-skip gating. When Oracle Prime is ENABLED, the auto-skip must NOT
      # fire until Prime has actually had its rescue attempt on THIS task —
      # otherwise, with loop_fail_limit (3) > same_task_hang_limit (2), the
      # auto-skip at 2 would pre-empt the Prime gate at 3 and Prime would never
      # run. So: skip is allowed when Prime is disabled, OR Prime already tried
      # this task. (When Prime is disabled this collapses to the original
      # behaviour — auto-skip at same_task_hang_limit.)
      prime_already_tried_this_task=0
      if [[ -n "$prime_rescue_attempted_for" && "$prime_rescue_attempted_for" == "$current_first_unchecked" ]]; then
        prime_already_tried_this_task=1
      fi
      auto_skip_allowed=0
      if [[ "${PRIME_ENABLED:-0}" -ne 1 || "$prime_already_tried_this_task" -eq 1 ]]; then
        auto_skip_allowed=1
      fi

      if (( same_task_hang_count >= SAME_TASK_HANG_LIMIT )) && [[ "$auto_skip_allowed" -eq 1 ]]; then
        warn "  ⏭  iter $iter hung on the SAME task ${same_task_hang_count}× in a row — auto-skipping the task."
        warn "     Task: $current_first_unchecked"
        if [[ "$prime_already_tried_this_task" -eq 1 ]]; then
          warn "     (Oracle Prime already attempted this task and could not unblock it — skipping.)"
        fi
        # Flip the first unchecked line to [x] with an auto-skip note,
        # then append a FOLLOW-UP tracker line so the work isn't lost.
        skip_note="<!-- auto-skipped $(timestamp) after ${same_task_hang_count} hangs in iters $((iter - same_task_hang_count + 1))-$iter — see .${PFX}/journal.md and FOLLOW-UP below -->"
        # macOS sed needs an empty backup extension to work in-place.
        # Match the FIRST '- [ ]' line and flip it. perl is more reliable
        # than sed for "first match only" across BSD/GNU.
        perl -i -pe '
          if (!$done && s/^(\s*-\s*)\[\s*\](\s+)(.+)$/$1\[x\]$2$3 '"$skip_note"'/) {
            $done = 1;
          }
        ' "$TRACKER"
        # Append a FOLLOW-UP item right after the autoskipped task. We do
        # this by re-finding the line we just flipped (it now has [x] and
        # our skip_note) and inserting after it.
        followup_text="- [ ] FOLLOW-UP (auto-added by ${PFX_UC} $(date -u +%Y-%m-%d)): re-attempt task auto-skipped after ${same_task_hang_count} hangs. Original task: $(printf '%s' "$current_first_unchecked" | sed 's/^\s*-\s*\[\s*\][\s]*//')"
        # Use awk to insert after the line containing our skip_note. The
        # skip_note is unique (timestamp) so this is safe.
        awk -v note="$skip_note" -v insert="$followup_text" '
          { print }
          $0 ~ note && !done { print insert; done = 1 }
        ' "$TRACKER" > "$TRACKER.tmp" && mv "$TRACKER.tmp" "$TRACKER"

        # Move the synthesized question to answered with an auto-skip note.
        if [[ -f "$newest_pending_q" ]]; then
          cat >> "$newest_pending_q" <<EOF2

---

## Answer (auto-skip by loop runner, $(timestamp))

This task was auto-skipped by the loop runner after $same_task_hang_count
consecutive hangs on the SAME tracker line. The synthesized question
above describes the hang; the oracle's prior advice did not lead to a
successful iter. The tracker line has been flipped to [x] with an
auto-skip note, and a FOLLOW-UP item has been added so the work
is not lost.

Continuing the loop on the next unchecked task.
EOF2
          mkdir -p .${PFX}/questions/answered/
          mv "$newest_pending_q" .${PFX}/questions/answered/ 2>/dev/null || true
        fi

        # Journal entry so the morning report surfaces this.
        ensure_questions_dirs
        cat >> .${PFX}/journal.md <<EOF3 2>/dev/null || true

## Auto-skip $(timestamp) — iter $iter
After $same_task_hang_count consecutive hangs on the same task, the loop runner
auto-skipped it and added a FOLLOW-UP item. Task was:

> $current_first_unchecked

Investigation: see iter logs in .${PFX}/iterations/iter-$(printf '%03d' $((iter - same_task_hang_count + 1)))/
through iter-$(printf '%03d' $iter)/, plus the synthesized question in
.${PFX}/questions/answered/.
EOF3

        # Reset counters — the next iter starts on a different task.
        same_task_hang_count=0
        prev_first_unchecked=""
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"
        read -r unchecked checked <<<"$(count_tasks "$TRACKER")"
        json_set "$STATE" "completed_tasks" "$checked"
        # Skip the oracle invocation below — we've handled it.
        say "    auto-skip done; advancing to next task. ($checked done / $((unchecked + checked)) total)"
        # Fall through to the normal end-of-iter accounting (no continue).
        # The next while iteration will pick up the next unchecked task.
        # We intentionally do NOT decrement iter here — the auto-skip
        # consumes the iter slot, which is correct accounting.
        # Done — skip to the bottom of the case block.
        true
      else
        say "  ? iter $iter raised a question (same-task hang ${same_task_hang_count}/${SAME_TASK_HANG_LIMIT}). Invoking oracle..."
      # Run the oracle. Failure here is non-fatal — we still continue (with a warn).
      # Pass --question explicitly: answer the EXACT question the loop is pausing on
      # ($newest_pending_q, computed above as `ls -1t | head -1`), never the oldest
      # orphan in pending/. This is the 2026-06-04 fix for the oracle-answers-wrong-file bug.
      if bash "$SCRIPT_DIR/${PFX}_answer_question.sh" --project-root "$PROJECT_ROOT" ${newest_pending_q:+--question "$newest_pending_q"} >> "$LOG_DIR/runner.log" 2>&1; then
        say "    oracle answered. Immediately retrying same task (no wasted iter)."
        # Reset consecutive_failures: a question is not a failure.
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"

        # Meta-fence override escalation (added 2026-05-26 — see loop_body.md §13
        # and oracle.md "Special case: subtype:scope_fence_override_requested").
        # If the just-answered question was a scope_fence_override_requested AND
        # the oracle answer's `decision:` field is anything other than `approved`,
        # halt to human. Two reasons:
        #   1. `rejected` means the oracle decided the fence stays — that's the
        #      human's job to override or rewrite the PRD.
        #   2. Missing/empty `decision:` is a malformed oracle answer; better
        #      to halt than to retry blindly.
        # The `approved` path falls through normally; the next iter will see
        # the approved answer in .${PFX}/questions/answered/ and apply the fix.
        if [[ "$_is_scope_fence_override" -eq 1 ]]; then
          # Find the newest answered file (the oracle moves the question there).
          newest_answered_q="$(ls -1t .${PFX}/questions/answered/Q-*.md 2>/dev/null | head -1 || true)"
          if [[ -n "$newest_answered_q" ]]; then
            decision_line="$(grep -m1 -E '^decision:[[:space:]]*' "$newest_answered_q" 2>/dev/null || true)"
            decision_value="$(printf '%s\n' "$decision_line" | sed -E 's/^decision:[[:space:]]*//' | tr -d '[:space:]')"
            if [[ "$decision_value" != "approved" ]]; then
              warn "  ⏸ Scope-fence override was NOT approved (decision='${decision_value:-MISSING}'). Halting loop."
              warn "     Question:  $newest_pending_q"
              warn "     Answer:    $newest_answered_q"
              warn "     This means the oracle reviewed the request to widen a PRD scope fence and"
              warn "     declined (or the answer was malformed). Read the answer file and either:"
              warn "       - rewrite the PRD scope fence yourself to permit the fix, OR"
              warn "       - apply the fix manually, then restart with --unlimited."
              json_set "$STATE" "status" "awaiting_human"
              json_set "$STATE" "blocked_on_question" "\"$newest_answered_q\""
              break
            else
              say "    Scope-fence override APPROVED by oracle — next iter will apply the bounded fix."
            fi
          fi
        fi
        # OPTIMIZATION (2026-05-23): instead of burning a full iter just to read
        # the oracle's answer, decrement iter so the while-loop's iter=$((iter+1))
        # brings us back to the same number, and `continue` to skip the end-of-loop
        # sleep. The next run_one_iter starts a fresh agent that reads the answer
        # from .${PFX}/questions/answered/ as part of its normal prompt, so the
        # question+answer round-trip costs ~1 oracle call (30-90s) instead of a
        # full wasted iter (~8-10 min).
        #
        # Guard: only do the immediate-retry once per iter. If the retry ALSO
        # asks a question, fall through normally to avoid an infinite Q&A loop.
        if [[ "${_q_retry_iter:-0}" -ne "$iter" ]]; then
          _q_retry_iter=$iter
          iter=$((iter - 1))
          continue
        else
          say "    (retry already used for iter $iter — proceeding to next iter normally)"
        fi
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
      fi  # end of same-task auto-skip vs oracle-invocation branching
      ;;
    ${PFX_UC}_ALL_DONE)
      say "  ✓ iter $iter reports ALL DONE"
      # HARDENED (2026-06-10): route the agent's self-reported ALL_DONE through
      # the SAME completion verifier as the tracker-complete path so a premature
      # "I'm done" still gets independently checked. REOPEN (rc 10) → keep looping.
      _TRACKER_COMPLETE_SEEN=1
      if [[ -f "$SCRIPT_DIR/_verify_complete.sh" ]]; then
        run_completion_verifier
        if (( _VC_RC == 10 )); then
          if [[ "${PRIME_ENABLED:-0}" -eq 1 ]]; then
            PRIME_ITER_REASON="verify_reopen: the agent self-reported ALL_DONE, but the post-loop requirements review (fresh-context oracle) compared the PRD against the real git diff and found unmet/partially-met requirements, re-opened as new tracker tasks. Review the re-opened tasks AND the existing code, diagnose what was missed, and genuinely complete the requirements (do not just re-stub)."
            say "ALL_DONE verification REOPENED the task list — next (fix) iter runs on Oracle Prime; continuing loop."
          else
            say "ALL_DONE verification REOPENED the task list — continuing loop (Prime disabled; cheap worker retries)."
          fi
          continue
        fi
      fi
      push_notify ralph_completed "iter $iter reports ALL DONE" 2>/dev/null || true
      json_set "$STATE" "status" "completed"
      break
      ;;
    ${PFX_UC}_WRONG_BRANCH)
      warn "Iter $iter reports wrong branch. Aborting."
      json_set "$STATE" "status" "aborted_wrong_branch"
      break
      ;;
    ${PFX_UC}_BLOCKED)
      # Convert BLOCKED into a question — oracle decides whether to skip the task or halt.
      # EXCEPTION: if the first unchecked task is marked "User-blocking" in the tracker,
      # we know up front no oracle answer can unblock it — halt and wait for a human.
      first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
      if [[ "$first_unchecked" == *"User-blocking"* ]] \
         || [[ "$first_unchecked" == *"user-blocking"* ]] \
         || [[ "$first_unchecked" == *"USER-BLOCKING"* ]]; then
        warn "  ⏸ iter $iter reports BLOCKED on a user-blocking task. Halting loop."
        warn "     Task: $first_unchecked"
        warn "     Resolve the blocker, then restart with: bash ~/.cursor/skills/${PFX}/scripts/${PFX}_run.sh --unlimited"
        json_set "$STATE" "status" "awaiting_human"
        json_set "$STATE" "blocked_on_task" "\"$(printf '%s' "$first_unchecked" | head -c 200 | sed 's/"/\\"/g')\""
        break
      fi
      warn "Iter $iter reports BLOCKED. Synthesizing oracle question instead of halting."
      ensure_questions_dirs
      synth_q_file=".${PFX}/questions/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter}-blocked.md"
      mkdir -p "$(dirname "$synth_q_file")"
      cat > "$synth_q_file" <<EOF
---
iter: $iter
task: ${first_unchecked:-"(unknown)"}
asked_at: $(timestamp)
severity: blocking
synthesized_by: ${PFX}_blocked_marker
---
# Question

Iter $iter exited \`${PFX_UC}_BLOCKED\` — the agent decided this task is genuinely unstartable
from inside the loop's sandbox (e.g. needs external infra, credentials, manual ops). It
left a journal entry explaining why.

## Context

- Iter log: \`.${PFX}/iterations/iter-$(printf '%03d' $iter)/agent.log\`
- Latest journal entries at the bottom of \`.${PFX}/journal.md\`

## Options I considered

1. **Skip the blocked task** — flip its checkbox to \`[x]\` with a journal note that it
   requires external action; the human will handle it during morning review. Loop proceeds.
2. **Halt the loop** — wake the human now.

## My default guess (if forced)

Option 1 (skip + flip). Per the M1 precedent, infrastructure tasks should not block
the Flutter loop. Only halt if NO subsequent task can make progress without this one.
EOF
      say "    auto-question written: $synth_q_file. Invoking oracle..."
      # Pass --question explicitly so the oracle answers THIS escalation, not the
      # oldest pending file (orphan questions from a prior run can otherwise win).
      if bash "$SCRIPT_DIR/${PFX}_answer_question.sh" --project-root "$PROJECT_ROOT" --question "$synth_q_file" >> "$LOG_DIR/runner.log" 2>&1; then
        say "    oracle answered the BLOCKED escalation. Immediately retrying (no wasted iter)."
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"
        qcount="$(json_get "$STATE" questions_raised)"
        [[ -z "$qcount" || "$qcount" == "null" ]] && qcount=0
        qcount=$((qcount + 1))
        json_set "$STATE" "questions_raised" "$qcount"
        # Same optimization: retry immediately after oracle answer.
        iter=$((iter - 1))
        continue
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

      # ---- LOOP-LEVEL ORACLE PRIME GATE on repeated UNKNOWN markers (2026-06-10) ----
      # ROOT-CAUSE FIX (ported from Homer): a worker that spirals WITHOUT a clean
      # exit marker — every iter "stopped after max rounds without calling done()"
      # => ${PFX_UC}_UNKNOWN — lands HERE in the catch-all. Unlike the
      # ${PFX_UC}_ITER_FAIL arm and the same-task-HANG arm, this arm had NO
      # Prime-rescue gate and NO oracle escalation; it just counted to
      # MAX_CONSECUTIVE_FAILURES and paused, so a weak worker stuck on a hard task
      # never got a strong Prime model to take over. Mirror the ITER_FAIL Prime gate:
      # at LOOP_PRIME_FAIL_LIMIT consecutive UNKNOWNs on the SAME first-unchecked
      # task, dispatch ONE Prime rescue iter (tried once per task), then a 3-fail
      # oracle escalation, then the pause cap. No-op when Prime is disabled.
      if [[ "${PRIME_ENABLED:-0}" -eq 1 \
            && -n "$current_first_unchecked" \
            && "$current_first_unchecked" != "$prime_rescue_attempted_for" \
            && $consecutive_failures -ge $LOOP_PRIME_FAIL_LIMIT ]]; then
        say "  ⭐ LOOP-LEVEL PRIME RESCUE: worker produced NO clean exit marker ${consecutive_failures}× on this task (spiral/never-called-done) — dispatching Prime."
        say "     Task: $current_first_unchecked"
        prime_rescue_attempted_for="$current_first_unchecked"
        PRIME_ITER_REASON="The cheap worker model spun WITHOUT finishing (no clean exit marker — 'stopped after max rounds without calling done()') ${consecutive_failures} iterations in a row on this task: \"$(printf '%s' "$current_first_unchecked" | head -c 200)\". The worker is in a spiral it can't escape (its repeated approach is wrong). Diagnose the true blocker and fix it so the task genuinely passes, then call done()."
        consecutive_failures=0
        json_set "$STATE" "consecutive_failures" "0"
        iter=$((iter - 1))
        continue
      fi

      # Oracle escalation at 3 consecutive UNKNOWNs (autonomous-mode), same as the
      # ITER_FAIL path: synthesize a question and let the oracle decide to reword,
      # skip, or halt — instead of silently counting to the pause cap. Only fires
      # AFTER Prime has had its single shot (or when Prime is disabled).
      if (( consecutive_failures == 3 )); then
        say "  ! 3 consecutive UNKNOWN markers — synthesizing question for the oracle (auto-escalation)"
        ensure_questions_dirs
        synth_q_file=".${PFX}/questions/pending/Q-$(date -u +%Y%m%dT%H%M%SZ)-iter${iter}-nomarker.md"
        first_unchecked="$(grep -nE '^\s*-\s*\[\s*\]' "$TRACKER" | head -1 | sed 's/^[0-9]*://' || true)"
        mkdir -p "$(dirname "$synth_q_file")"
        cat > "$synth_q_file" <<EOF
---
iter: $iter
task: ${first_unchecked:-"(unknown)"}
asked_at: $(timestamp)
severity: blocking
synthesized_by: unknown_marker_escalation
---
# Question

The loop has now ended $consecutive_failures iterations in a row with NO clean exit
marker (the worker "stopped after max rounds without calling done()"). This is a
spiral the worker cannot escape on its own — it keeps doing work but never finishes.

## Context

- Latest iter logs: \`.${PFX}/iterations/iter-$(printf '%03d' $iter)/agent.log\`
- Recent guardrail lessons: bottom of \`.${PFX}/guardrails.md\`
- Recent journal entries: bottom of \`.${PFX}/journal.md\`

## Options I considered

1. **Reword/split the task** — it may be too broad for one iter (the worker keeps
   running out of rounds before it can finish).
2. **Skip the task** — flip its checkbox to \`[x]\` with a journal note, add a
   FOLLOW-UP, and proceed.
3. **Halt the loop** — wake the human if the task is critical and unskippable.

## My default guess (if forced)

Option 1 (reword/split). A worker that never calls done() is almost always being
asked to do too much per iter; splitting unblocks. Halt only if architectural.
EOF
        say "    auto-question written: $synth_q_file. Invoking oracle..."
        if bash "$SCRIPT_DIR/${PFX}_answer_question.sh" --project-root "$PROJECT_ROOT" --question "$synth_q_file" >> "$LOG_DIR/runner.log" 2>&1; then
          say "    oracle answered the no-marker question. Immediately retrying (no wasted iter)."
          consecutive_failures=0
          json_set "$STATE" "consecutive_failures" "0"
          qcount="$(json_get "$STATE" questions_raised)"
          [[ -z "$qcount" || "$qcount" == "null" ]] && qcount=0
          qcount=$((qcount + 1))
          json_set "$STATE" "questions_raised" "$qcount"
          iter=$((iter - 1))
          continue
        else
          warn "    oracle could not resolve the no-marker spiral. Continuing — may pause at $MAX_CONSECUTIVE_FAILURES."
        fi
      elif (( consecutive_failures >= MAX_CONSECUTIVE_FAILURES )); then
        warn "Max consecutive failures (unknown markers). Pausing."
        json_set "$STATE" "status" "paused_max_failures"
        push_notify ralph_halted "iter $iter: $consecutive_failures iters with no exit marker (worker spiral) — loop paused" 2>/dev/null || true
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
  final_status="finished"
fi
say "Loop finished. Status: $final_status. Tasks: $checked / $((unchecked + checked)). Iters run: $iter. Questions raised: $(json_get "$STATE" questions_raised)."

# ----- Mark this loop's queue.json entry as completed -----
# CRITICAL fix (2026-05-25): when a loop finishes cleanly, mark the entry in
# .${PFX}/queue.json whose prd_path matches running_prd_path as status="completed".
# Without this, archive_and_advance saw the entry as still "pending" and
# re-popped the SAME PRD, spawning a redundant loop. This belt-and-suspenders
# fix runs HERE (live queue.json) and there's a self-heal in
# archive_and_advance.sh that runs on the archive's queue.json too — either
# path closes the loop.
if [[ -f ".${PFX}/queue.json" && -f "$STATE" ]]; then
  RUNNING_PRD="$(python3 -c "import json; print(json.load(open('$STATE')).get('running_prd_path','') or '')" 2>/dev/null || echo "")"
  if [[ -n "$RUNNING_PRD" ]]; then
    python3 - .${PFX}/queue.json "$RUNNING_PRD" "$final_status" <<'PY' || true
import json, sys
qpath, prd_abs, status = sys.argv[1:]
# Map loop final_status -> queue entry status. completed/finished -> completed.
# Anything else (paused/awaiting_human/killed/stopped) -> failed so we don't
# accidentally re-pop on next archive_and_advance.
new_st = 'completed' if status in ('completed', 'finished') else 'failed'
try:
    with open(qpath) as f:
        q = json.load(f)
except Exception:
    sys.exit(0)
changed = False
for e in q.get('entries', []):
    if e.get('prd_path') == prd_abs and e.get('status', 'pending') != new_st:
        e['status'] = new_st
        changed = True
if changed:
    with open(qpath, 'w') as f:
        json.dump(q, f, indent=2)
    print(f"[loop] marked queue entry {prd_abs} as {new_st}", file=sys.stderr)
PY
  fi
fi

# ----- Queue advance: if this run completed cleanly AND there's a queued PRD, archive .${PFX}/ and start the next one -----
case "$final_status" in
  completed|finished)
    if [[ -f ".${PFX}/queue.json" ]]; then
      has_pending="$(python3 -c "import json; q=json.load(open('.${PFX}/queue.json')); print(any(e.get('status','pending')=='pending' for e in q.get('entries',[])))" 2>/dev/null || echo False)"
      if [[ "$has_pending" == "True" ]]; then
        say "Queue has pending PRD(s). Archiving this run and starting the next..."
        # The archive helper does: rename .homer -> .homer-<slug>, init next PRD, spawn ${PFX}_run.sh.
        # It refuses to advance if status is not completed/finished, so this is safe.
        bash "$SCRIPT_DIR/${PFX}_archive_and_advance.sh" --project-root "$PROJECT_ROOT" || warn "archive_and_advance failed; queue not advanced"
      fi
    fi
    ;;
  *)
    # paused_max_failures, awaiting_human, killed, stopped — queue HALTED on purpose.
    if [[ -f ".${PFX}/queue.json" ]]; then
      has_pending="$(python3 -c "import json; q=json.load(open('.${PFX}/queue.json')); print(any(e.get('status','pending')=='pending' for e in q.get('entries',[])))" 2>/dev/null || echo False)"
      if [[ "$has_pending" == "True" ]]; then
        say "Status is '$final_status' — queue HALTED. Resolve and restart manually to advance."
      fi
    fi
    ;;
esac
