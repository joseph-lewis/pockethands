#!/usr/bin/env bash
# ralph_runner_openhands.sh — per-iteration runner that drives a Ralph iter as
# a user-turn into a server-managed OpenHands conversation.
#
# Why this exists (PRD POCKETHANDS_RALPH_MULTI_MODEL_RUNNER §4.2): the
# claude-tmux runner is Anthropic-only and the python runner has no MCPs/skills.
# This third runner.kind ("openhands-conversation") drives each iter through the
# user's existing per-user OpenHands conversation, using the user's active
# LlmProfile (ANY model OpenHands supports) inside the user's JWT-isolated
# sandbox. No `claude` binary, no tmux, no Anthropic credentials.
#
# Contract (identical to ralph_runner.py / ralph_runner_claude.sh so the
# dispatch in _loop_inner.sh barely changes):
#   Required:
#     --prompt-file <PATH>        the per-iter prompt the agent must follow
#     --workspace <DIR>           absolute path to project root
#     --idle-timeout-sec <N>      watchdog — exit if no new event for this long
#     --total-timeout-sec <N>     hard ceiling regardless of activity
#   Optional:
#     --config <PATH>             defaults to <workspace>/.ralph/config.json
#     --verbose                   structured curl/state log to stderr
#
# Everything model-specific lives in .ralph/config.json → runner.openhands.
#
# Output contract:
#   stdout      assistant message bodies (the driver captures into $ITER_LOG)
#   last line   one of RALPH_ITER_OK | RALPH_ITER_FAIL | RALPH_QUESTION |
#               RALPH_ALL_DONE | RALPH_WRONG_BRANCH | RALPH_BLOCKED |
#               RALPH_ORACLE_OK | RALPH_ORACLE_DUPLICATE | RALPH_ORACLE_FAIL,
#               or a RALPH_API_OFFLINE: ... transient marker the driver retries.
#   exit code   0 on clean termination (marker emitted); the driver classifies.
#
# Test seams (used by tests/scripts/test_ralph_runner_openhands.sh):
#   RALPH_OH_RUNNER_LIB=1   source this file for its functions WITHOUT running.
#   RALPH_OH_CURL_BIN=...   override the curl binary with a test double.
#
# Bash 3.2 compatible (macOS /bin/bash): no `${!x:-}` indirection-with-default,
# no associative arrays, no mapfile, no ${var^^}.

set -uo pipefail

# -------- Globals (init for `set -u`) --------
OH_HTTP_STATUS=""
OH_BODY=""
OH_CONV_ID=""
OH_JWT=""
OH_VERBOSE=0
OH_CURL_TIMEOUT="${OH_CURL_TIMEOUT:-60}"

# -------- Oracle Prime in-iter spiral detection state (PRD §4.1, T4) --------
# The runner derives the spiral signal from the event stream it already polls —
# no new server endpoint. A "spiral" is the SAME agent-action signature seen
# OH_SPIRAL_THRESHOLD action events in a row (no distinct action between). T4
# detects + raises the signal; takeover/handback (T5) consumes OH_SPIRAL_DECLARED.
OH_SPIRAL_THRESHOLD="${OH_SPIRAL_THRESHOLD:-3}"   # in-iter rounds before a spiral (min 2)
OH_SPIRAL_LAST_SIG=""        # last countable action signature seen
OH_SPIRAL_COUNT=0            # consecutive repeats of OH_SPIRAL_LAST_SIG
OH_SPIRAL_DECLARED=0         # 1 once a spiral has been declared this iter
OH_SPIRAL_SEEN_IDS=""        # processed event ids (poll-overlap dedup guard)
OH_PRIME_ACTIVE=0            # 1 while Prime drives (detection suspended — T5)
OH_SOH=$'\001'               # field delimiter between event id and signature

# -------- PER_ROLE_CASCADE (Phase 2) — worker fallback cascade state --------
# The OH runner falls through these saved-profile NAMEs, in order, when the
# PRIMARY worker profile produces a model-capability failure (can't tool-call,
# ErrorEvent/API failure, or context-overflow) — switching the SAME conversation
# via switch_profile and re-sending the same turn, until one profile makes
# progress or the list is exhausted (then the original marker stands). This is
# distinct from Oracle-Prime takeover (which handles repeated-action SPIRALS):
# the cascade handles "this model is the wrong tool for the job / is failing".
OH_WORKER_FALLBACKS=()       # ordered fallback profile NAMEs (from config)
OH_CASCADE_IDX=0             # how many fallbacks consumed so far this iter
OH_TURN_MARKER=""            # marker the LAST poll-loop turn ended on (set at exits)

# -------- Oracle Prime takeover/handback state (PRD §4.2/§4.3, T5) --------
# On a declared spiral, the runner switches the SAME conversation's profile to
# the resolved Prime profile (switch_profile), injects a takeover briefing, and
# suspends detection while Prime drives. Prime returns control by emitting the
# RALPH_PRIME_HANDBACK: sentinel OR by hitting the prime_max_rounds backstop —
# either way the runner switches back to the Worker profile + injects a resume
# briefing. A failed switch_profile degrades to the pre-Prime advisory (§4.4).
OH_PRIME_ENABLED="${OH_PRIME_ENABLED:-false}"     # oracle_prime.enabled (gate)
OH_PRIME_PROFILE="${OH_PRIME_PROFILE:-}"          # resolved Prime profile NAME (§4.5)
OH_WORKER_PROFILE="${OH_WORKER_PROFILE:-}"        # Worker profile NAME (for handback)
OH_PRIME_MAX_ROUNDS="${OH_PRIME_MAX_ROUNDS:-8}"   # hard rounds cap per takeover (§4.3); 12→8 2026-06-10 (force earlier handback, cheaper)
OH_PRIME_ROUNDS=0                                  # action rounds counted while Prime drives
OH_PROGRESS_WS=""                                  # workspace dir for git fingerprint (set in oh_main)

# In-iter Prime takeover telemetry (2026-06-10, Autopilot parity with Homer).
# Homer surfaces in-iter SPIRAL / PROGRESS-STALL takeovers in its GUI portal via
# a SQLite `rescues` ledger. Autopilot has no such ledger — its only status
# surface is `state.json`, read by ralph_supervisor.get_status() → the GoCode
# app. So we persist per-kind takeover counters into state.json here; the server
# exposes them so the app CAN show "Prime stepped in N times" (parity with
# Homer's portal). Without this, in-iter takeovers were invisible end-to-end.
OH_STATE_FILE=""                                   # .ralph/state.json (set in oh_main)

# jq projection: for each agent ActionEvent emit "<id>\001<tool>|<key>" in
# arrival order. Signature per §4.1: file tools → (tool, path); shell → (tool,
# first 80 chars of command); other tools → (tool, stable arg) if one exists,
# else the action is dropped (NOT counted — avoid false positives). Observation,
# message, error and non-agent events are ignored.
OH_SPIRAL_JQ='
  (.items // .events // [])[]
  | select((.source // "") == "agent" and (.kind // "") == "ActionEvent")
  | ((.tool_name // .tool // "") | tostring) as $tool
  | (.action // .args // {}) as $a
  | (
      if ($tool | ascii_downcase | test("bash|shell|exec|run|cmd")) then
        (($a.command // $a.cmd // "") | tostring | .[0:80])
      elif ($tool | ascii_downcase | test("editor|file|read|write|view|edit|str_replace")) then
        (($a.path // $a.file // "") | tostring)
      else
        (($a.path // $a.command // $a.url // $a.query // "") | tostring)
      end
    ) as $key
  | select($tool != "" and $key != "")
  | ((.id // .event_id // "") | tostring) + "" + $tool + "|" + $key'

# -------- Semantic progress-stall detection (2026-06-10, ported from Homer) ----
# OH_SPIRAL_JQ catches the SAME action repeated N times. It does NOT catch a
# "semantic spiral": the worker makes lots of DIFFERENT tool calls round after
# round but never actually changes the repo (no git delta) and never makes a
# real external interaction (no MCP/Marionette call). That is the failure mode
# the user hit on the emulator task. We detect it with a cheap git-worktree
# fingerprint checked across poll rounds: if OH_PROGRESS_STALL_ROUNDS consecutive
# poll rounds carry agent actions but the worktree fingerprint never changes AND
# no MCP tool fired, inject a one-shot "you're not making progress" advisory (or,
# when Prime is enabled, hand to Prime exactly like a same-action spiral).
# If the env provides OH_PROGRESS_STALL_ROUNDS, honor it AND pin it (a test seam)
# so oh_main's config read doesn't clobber it.
if [[ -n "${OH_PROGRESS_STALL_ROUNDS:-}" ]]; then OH_PROGRESS_STALL_ROUNDS_ENV_SET=1; fi
OH_PROGRESS_STALL_ROUNDS="${OH_PROGRESS_STALL_ROUNDS:-4}"   # action rounds w/ no git/MCP delta
OH_PROGRESS_LAST_FP=""        # last git-worktree fingerprint observed
OH_PROGRESS_STALL_COUNT=0     # consecutive action-bearing rounds with no progress
OH_PROGRESS_INJECTED=0        # 1 once we've advised this iter (advise once)

# OH_PROGRESS_JQ: classify ANY agent ActionEvent (broad — includes MCP/Marionette
# tools that OH_SPIRAL_JQ deliberately drops because they carry no stable spiral
# key). Used ONLY for "did the agent DO anything this round" + MCP-as-progress,
# NOT for spiral keying. Emits one line per agent ActionEvent: "mcp" or "other".
OH_PROGRESS_JQ='
  (.items // .events // [])[]
  | select((.source // "") == "agent" and (.kind // "") == "ActionEvent")
  | ((.tool_name // .tool // "") | tostring | ascii_downcase) as $tool
  | (if ($tool | test("mcp|marionette|playwright|browser|firebase|supabase|obsidian|sentinel")) then "mcp" else "other" end)'

# oh_worktree_fingerprint <workspace>: cheap hash of the git working-tree state,
# or empty on any error (non-git dir / no git). Mirrors Homer's _worktree_fingerprint.
oh_worktree_fingerprint() {
  local ws="$1" out
  command -v git >/dev/null 2>&1 || { printf ''; return 0; }
  out="$( { cd "$ws" 2>/dev/null && { git status --porcelain 2>/dev/null; git diff --stat 2>/dev/null; }; } | cksum 2>/dev/null)"
  printf '%s' "$out"
}

# oh_progress_reset: clear the semantic-stall tracker (start of iter / after a
# takeover-handback, so Prime's work doesn't count against the worker).
oh_progress_reset() {
  OH_PROGRESS_LAST_FP=""
  OH_PROGRESS_STALL_COUNT=0
  OH_PROGRESS_INJECTED=0
}

# Anchored marker regex. Markers must be on their OWN line, as the LAST
# non-empty line of the assistant output. Includes the RALPH_ORACLE_* family
# (the oracle reuses this same runner — PRD §9.1).
OH_MARKER_RE='^(RALPH_(ITER_OK|ITER_FAIL|QUESTION|ALL_DONE|WRONG_BRANCH|BLOCKED)|RALPH_ORACLE_(OK|DUPLICATE|FAIL))$'

# -------- Logging (JWT is NEVER logged — PRD §8.6) --------
log() { [[ "${OH_VERBOSE:-0}" -eq 1 ]] && echo "[ralph_runner_openhands] $*" >&2; return 0; }
err() { echo "[ralph_runner_openhands ERROR] $*" >&2; }
log_curl() {
  # $1=method $2=url $3=status $4=extra. URL carries no secret (JWT is a header).
  log "curl $1 $2 -> $3${4:+ ($4)}"
  return 0
}

# -------- Portable ISO-8601 UTC timestamp (GNU date µs; BSD date falls back) --------
oh_now_iso() {
  local t
  t="$(date -u +%Y-%m-%dT%H:%M:%S.%6NZ 2>/dev/null)"
  if [[ -n "$t" && "$t" != *N* && "$t" != *%* ]]; then
    printf '%s\n' "$t"
  else
    printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)"
  fi
}

# -------- Marker detection --------
# oh_detect_marker <text>: echo the marker + return 0 iff the LAST non-empty
# line (trailing whitespace stripped) is exactly a RALPH_* marker; else return 1.
oh_detect_marker() {
  local text="$1" last_line
  last_line="$(printf '%s' "$text" | awk 'NF{ln=$0} END{print ln}')"
  last_line="$(printf '%s' "$last_line" | sed 's/[[:space:]]*$//')"
  if [[ "$last_line" =~ $OH_MARKER_RE ]]; then
    printf '%s\n' "$last_line"
    return 0
  fi
  return 1
}

# -------- The system-message suffix the runner ALWAYS appends (PRD §8.3) --------
oh_build_system_suffix() {
  local user_suffix="$1" contract
  contract="$(cat <<'EOF'
You are running inside a Ralph autonomous loop iter on behalf of the user. The
user's task for this iter is in the user message below. When you have finished
THIS iter (whether successful or not), your FINAL assistant message MUST end
with exactly one of these tokens on its own last line:

  RALPH_ITER_OK         — the iter completed its task successfully
  RALPH_ITER_FAIL       — the iter could not complete its task
  RALPH_QUESTION        — you need a human to answer something before you can
                          proceed (write the question above the marker)
  RALPH_ALL_DONE        — the entire PRD's tracker is complete; stop the loop
  RALPH_WRONG_BRANCH    — the workspace is on an unexpected git branch; do not
                          modify anything else
  RALPH_BLOCKED         — you've hit something that needs human attention but
                          isn't a question (e.g. an MCP outage)

Do NOT emit any of these tokens until you are completely done with the iter. Do
NOT explain the contract — just emit the right token when finished.
EOF
)"
  if [[ -n "$user_suffix" && "$user_suffix" != "null" ]]; then
    printf '%s\n\n%s\n' "$user_suffix" "$contract"
  else
    printf '%s\n' "$contract"
  fi
}

# -------- curl wrapper: sets OH_HTTP_STATUS + OH_BODY (PRD §8.4/§8.6) --------
# Usage: oh_curl METHOD URL [DATA_JSON]
# Returns curl's exit code (0 even on HTTP error — body+status captured;
# non-zero only on a network-layer failure).
oh_curl() {
  local method="$1" url="$2" data="${3:-}"
  local bin="${RALPH_OH_CURL_BIN:-curl}"
  local args raw rc
  args=(-sS -m "$OH_CURL_TIMEOUT" -w $'\n%{http_code}' -X "$method" "$url"
        -H "Authorization: Bearer $OH_JWT" -H "Content-Type: application/json")
  [[ -n "$data" ]] && args+=(-d "$data")
  raw="$("$bin" "${args[@]}" 2>/dev/null)"; rc=$?
  if (( rc != 0 )); then
    OH_HTTP_STATUS="000"; OH_BODY=""
    log_curl "$method" "$url" "000" "curl-rc=$rc"
    return "$rc"
  fi
  OH_HTTP_STATUS="${raw##*$'\n'}"
  OH_BODY="${raw%$'\n'*}"
  # raw with no embedded newline (no body) → guard against echoing status as body
  [[ "$OH_BODY" == "$raw" ]] && OH_BODY=""
  log_curl "$method" "$url" "$OH_HTTP_STATUS" ""
  return 0
}

# Classify a captured HTTP status into a terminal marker (echo + return non-zero
# to signal the caller to stop), or return 0 to continue. 401 is BLOCKED (retry
# won't help — PRD §9.7); 5xx is API_OFFLINE (retry); other non-2xx is BLOCKED.
oh_check_status() {
  local what="$1"
  if [[ "$OH_HTTP_STATUS" == "401" ]]; then echo "RALPH_BLOCKED: jwt expired"; return 1; fi
  if [[ "$OH_HTTP_STATUS" =~ ^2 ]]; then return 0; fi
  if [[ "$OH_HTTP_STATUS" =~ ^5 ]]; then echo "RALPH_API_OFFLINE: $what HTTP $OH_HTTP_STATUS"; return 1; fi
  echo "RALPH_BLOCKED: $what HTTP $OH_HTTP_STATUS"
  return 1
}

# -------- Create a fresh conversation; persist id into config + state --------
oh_create_conversation() {
  local base="$1" repo="$2" branch="$3" prof="$4" sys="$5" prompt="$6" ws="$7" cfg="$8" state="$9"
  local payload task_id conv_id tmp
  # Phase 1: stream-start — spins up the sandbox and registers the conversation.
  # The server always stores initial_message.run=false; we must call send-message
  # after the sandbox is READY to actually execute the first prompt.
  payload="$(jq -n \
    --arg repo "$repo" --arg branch "$branch" --arg model "$prof" \
    --arg sys "$sys" --arg title "Ralph loop: $(basename "$ws")" --arg text "$prompt" \
    '{
       selected_repository:   (if $repo   == "" then null else $repo   end),
       selected_branch:       (if $branch == "" then null else $branch end),
       git_provider:          "github",
       llm_model:             (if $model  == "" then null else $model  end),
       system_message_suffix: (if $sys    == "" then null else $sys    end),
       title: $title,
       initial_message: { role: "user", content: [{type:"text", text:$text}] },
       trigger: "openhands_api"
     }')"
  if ! oh_curl POST "$base/api/v1/app-conversations/stream-start" "$payload"; then
    echo "RALPH_API_OFFLINE: create-conversation curl failed"; return 1
  fi
  oh_check_status "create-conversation" || return 1
  # stream-start returns a JSON array; first element contains the task id
  task_id="$(printf '%s' "$OH_BODY" | python3 -c "
import json,sys
raw=sys.stdin.read().strip()
# streaming body may be multiple newline-separated JSON objects; take the first
for line in raw.splitlines():
    line=line.strip().lstrip('[').rstrip(',')
    if not line: continue
    try:
        d=json.loads(line)
        print(d.get('id',''))
        break
    except: pass
" 2>/dev/null)"
  if [[ -z "$task_id" || "$task_id" == "null" ]]; then
    echo "RALPH_BLOCKED: no task_id in stream-start response"; return 1
  fi
  log "stream-start task_id=$task_id — polling for READY..."
  # Phase 2: poll start-tasks until app_conversation_id is set (sandbox READY)
  local deadline; deadline=$(( $(date +%s) + 120 ))
  conv_id=""
  while [[ -z "$conv_id" || "$conv_id" == "null" ]]; do
    if (( $(date +%s) > deadline )); then
      echo "RALPH_BLOCKED: sandbox did not become READY within 120s"; return 1
    fi
    sleep 3
    if ! oh_curl GET "$base/api/v1/app-conversations/start-tasks/search?limit=50" ""; then
      log "start-tasks poll error (will retry)"
      continue
    fi
    conv_id="$(printf '%s' "$OH_BODY" | python3 -c "
import json,sys
d=json.load(sys.stdin)
for item in d.get('items',d.get('tasks',[])):
    if item.get('id')=='$task_id':
        print(item.get('app_conversation_id') or '')
        break
" 2>/dev/null)"
  done
  log "sandbox READY — conversation_id=$conv_id"
  OH_CONV_ID="$conv_id"
  tmp="$(mktemp)"; jq --arg id "$conv_id" '.runner.openhands.conversation_id = $id' "$cfg" >"$tmp" && mv "$tmp" "$cfg"
  if [[ -f "$state" ]]; then
    tmp="$(mktemp)"; jq --arg id "$conv_id" '.runner_conversation_id = $id' "$state" >"$tmp" && mv "$tmp" "$state"
  fi
  # Phase 3: send-message to actually run the first prompt.
  #
  # CRITICAL TIMING (diagnosed 2026-06-02): start-tasks reports READY when the
  # sandbox CONTAINER is up and /health returns 200, but the agent server's
  # events POST handler inside the sandbox does NOT accept requests for ~40-45s
  # after that. A POST before then HANGS until the app-server's 30s httpx
  # timeout fires -> 502 "Failed to reach agent server".
  #
  # WORSE: firing a SECOND send-message while the first is still hung pile-ups
  # on the sandbox's per-conversation async lock and permanently DEADLOCKS the
  # conversation (every subsequent POST then hangs forever, even after warmup).
  # So we must (a) wait out the warmup BEFORE the first POST, and (b) never let
  # retries overlap — each attempt must fully return (the 30s timeout) before
  # the next fires, with generous spacing. A clean single POST after warmup
  # returns 200 in <1s.
  log "waiting 45s for sandbox events handler to warm up before first send-message..."
  sleep 45
  local sm_attempt sm_ok=0 sm_max=5
  for (( sm_attempt=1; sm_attempt<=sm_max; sm_attempt++ )); do
    local sm_payload
    sm_payload="$(jq -n --arg text "$prompt" '{ role:"user", content:[{type:"text",text:$text}], run:true }')"
    # oh_curl blocks until the request returns or times out — retries never overlap.
    if oh_curl POST "$base/api/v1/app-conversations/$conv_id/send-message" "$sm_payload"; then
      if [[ "$OH_HTTP_STATUS" =~ ^2 ]]; then
        log "send-message OK (attempt $sm_attempt)"
        sm_ok=1; break
      elif [[ "$OH_HTTP_STATUS" =~ ^5 ]]; then
        log "send-message HTTP $OH_HTTP_STATUS (attempt $sm_attempt/$sm_max) — sandbox not ready, waiting 20s..."
        sleep 20
      else
        echo "RALPH_BLOCKED: send-message HTTP $OH_HTTP_STATUS"; return 1
      fi
    else
      log "send-message curl error (attempt $sm_attempt/$sm_max) — waiting 20s..."
      sleep 20
    fi
  done
  if [[ "$sm_ok" -eq 0 ]]; then
    echo "RALPH_API_OFFLINE: send-message failed after $sm_max attempts (HTTP $OH_HTTP_STATUS)"; return 1
  fi
  return 0
}

# -------- Resume an existing conversation with a user-turn --------
oh_send_message() {
  local base="$1" conv_id="$2" prompt="$3"
  local payload
  payload="$(jq -n --arg text "$prompt" '{ role:"user", content:[{type:"text",text:$text}], run:true }')"
  if ! oh_curl POST "$base/api/v1/app-conversations/$conv_id/send-message" "$payload"; then
    echo "RALPH_API_OFFLINE: send-message curl failed"; return 1
  fi
  oh_check_status "send-message" || return 1
  log "resumed conversation $conv_id"
  return 0
}

# -------- Oracle Prime in-iter spiral detection (PRD §4.1, T4) --------
# oh_event_signature <event_json>: echo the spiral signature "tool|key" for a
# single agent ActionEvent, or empty if it is not a countable action. Pure —
# does not touch the rolling tracker. Mirrors OH_SPIRAL_JQ but drops the id field.
oh_event_signature() {
  local ev="$1"
  printf '{"items":[%s]}' "$ev" \
    | jq -r "$OH_SPIRAL_JQ" 2>/dev/null \
    | head -n1 \
    | sed "s/^[^$OH_SOH]*$OH_SOH//"
}

# oh_spiral_reset: clear the rolling tracker. Called after a takeover/handback
# (T5) and at the start of an iter so a fresh conversation starts clean.
oh_spiral_reset() {
  OH_SPIRAL_LAST_SIG=""
  OH_SPIRAL_COUNT=0
  OH_SPIRAL_DECLARED=0
  OH_SPIRAL_SEEN_IDS=""
}

# oh_spiral_feed <events_json>: fold a fetched events blob into the rolling
# same-signature tracker, processing agent ActionEvents in arrival order. The
# instant one signature reaches OH_SPIRAL_THRESHOLD in a row (with no distinct
# action between — a distinct signature resets the run, exactly the "no
# successful state change between them" rule of §4.1), set OH_SPIRAL_DECLARED=1
# and return 0. Otherwise return 1. Idempotent per event id, so the poll loop's
# inclusive `timestamp__gte` re-fetch can never double-count a boundary event.
oh_spiral_feed() {
  local events="$1" line eid sig
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    eid="${line%%$OH_SOH*}"
    sig="${line#*$OH_SOH}"
    # Dedup already-processed events (poll-overlap guard); skip only when id known.
    if [[ -n "$eid" ]]; then
      case "$OH_SPIRAL_SEEN_IDS" in
        *"$OH_SOH$eid$OH_SOH"*) continue ;;
      esac
      OH_SPIRAL_SEEN_IDS="${OH_SPIRAL_SEEN_IDS}$OH_SOH$eid$OH_SOH"
    fi
    if [[ "$sig" == "$OH_SPIRAL_LAST_SIG" ]]; then
      OH_SPIRAL_COUNT=$(( OH_SPIRAL_COUNT + 1 ))
    else
      OH_SPIRAL_LAST_SIG="$sig"
      OH_SPIRAL_COUNT=1
    fi
    if (( OH_SPIRAL_COUNT >= OH_SPIRAL_THRESHOLD )); then
      OH_SPIRAL_DECLARED=1
      log "in-iter spiral declared: signature repeated ${OH_SPIRAL_COUNT}x (>= ${OH_SPIRAL_THRESHOLD})"
      return 0
    fi
  done < <(printf '%s' "$events" | jq -r "$OH_SPIRAL_JQ" 2>/dev/null)
  return 1
}

# -------- Oracle Prime takeover / handback (PRD §4.2/§4.3, T5) --------
# Markers parsed in-band (NOT terminal markers — they must not end the iter).
OH_HANDBACK_RE='RALPH_PRIME_HANDBACK:'

# oh_switch_profile <base> <conv_id> <profile>: POST the native switch_profile
# endpoint to repoint the RUNNING conversation's LLM at a saved profile (same
# conversation/sandbox/files/shell/MCP — only the model changes, PRD §3.2/§4.2).
# Returns 0 on 2xx, non-zero otherwise. NEVER emits a terminal marker — a failed
# switch must degrade to the advisory, never abort the iter (§4.4/§7.6).
oh_switch_profile() {
  local base="$1" conv_id="$2" profile="$3" payload
  payload="$(jq -nc --arg p "$profile" '{profile_name:$p}')"
  if ! oh_curl POST "$base/api/v1/app-conversations/$conv_id/switch_profile" "$payload"; then
    log "switch_profile curl error (profile=$profile)"; return 1
  fi
  if [[ "$OH_HTTP_STATUS" =~ ^2 ]]; then
    log "switch_profile -> $profile OK"; return 0
  fi
  log "switch_profile -> $profile HTTP $OH_HTTP_STATUS"; return 1
}

# oh_post_turn <base> <conv_id> <text>: send a plain user-turn (briefing /
# advisory) into the conversation with run:true. Soft — logs + returns non-zero
# on failure, never emits a terminal marker.
oh_post_turn() {
  local base="$1" conv_id="$2" text="$3" payload
  payload="$(jq -nc --arg t "$text" '{role:"user", content:[{type:"text",text:$t}], run:true}')"
  if ! oh_curl POST "$base/api/v1/app-conversations/$conv_id/send-message" "$payload"; then
    log "post-turn curl error"; return 1
  fi
  [[ "$OH_HTTP_STATUS" =~ ^2 ]] && return 0
  log "post-turn HTTP $OH_HTTP_STATUS"; return 1
}

# oh_prime_advisory <base> <conv_id> <signature>: the pre-Prime lightweight
# advisory (§4.4) — inject a "you're spiralling, reconsider" user-turn, then
# reset the tracker so we advise once per spiral, not every poll.
oh_prime_advisory() {
  local base="$1" conv_id="$2" sig="$3" msg
  msg="You appear to be repeating the same action ($sig) without making progress. Stop and reconsider your whole approach: the real fix is most likely a DIFFERENT command, flag, or environment change — not another identical attempt."
  oh_post_turn "$base" "$conv_id" "$msg" || true
  oh_spiral_reset
}

# oh_bump_takeover <kind>: atomically increment the per-kind in-iter Prime
# takeover counter in state.json (kind ∈ spiral|progress_stall), plus a combined
# total. Mirrors Homer's `rescues` ledger as the data source the GoCode app can
# read via ralph_supervisor.get_status(). Best-effort: a missing/locked/invalid
# state.json is tolerated (the counter is telemetry, never load-bearing). Keys:
#   prime_takeovers_total, prime_takeovers_spiral, prime_takeovers_progress_stall
oh_bump_takeover() {
  local kind="${1:-in_iter}" key tmp
  [[ -n "$OH_STATE_FILE" && -f "$OH_STATE_FILE" ]] || return 0
  case "$kind" in
    spiral)         key="prime_takeovers_spiral" ;;
    progress_stall) key="prime_takeovers_progress_stall" ;;
    *)              key="prime_takeovers_other" ;;
  esac
  command -v jq >/dev/null 2>&1 || return 0
  tmp="$(mktemp 2>/dev/null)" || return 0
  if jq --arg k "$key" \
        '(.[$k] // 0) as $c | .[$k] = ($c + 1)
         | (.prime_takeovers_total // 0) as $t | .prime_takeovers_total = ($t + 1)' \
        "$OH_STATE_FILE" >"$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
    mv "$tmp" "$OH_STATE_FILE"
  else
    rm -f "$tmp" 2>/dev/null
  fi
  return 0
}

# oh_prime_takeover <base> <conv_id> <prime_profile> <signature> [kind]: switch
# the conversation to the Prime profile, inject the takeover briefing, suspend
# detection. On a switch_profile error, degrade to the advisory (§4.4) and
# return 1. On success return 0 with OH_PRIME_ACTIVE=1. `kind` (spiral|
# progress_stall) drives the state.json takeover counter (2026-06-10).
oh_prime_takeover() {
  local base="$1" conv_id="$2" prime="$3" sig="$4" kind="${5:-spiral}" briefing
  if ! oh_switch_profile "$base" "$conv_id" "$prime"; then
    log "takeover switch_profile failed — degrading to advisory"
    oh_prime_advisory "$base" "$conv_id" "$sig"
    return 1
  fi
  briefing="You are now in control of this conversation. The previous (cheaper) worker model got stuck ($sig) — repeating actions or running tools with no real progress. SCOPE DISCIPLINE: you are an EXPENSIVE model on a SHORT leash. Do the MINIMUM to break THIS specific blocker, then hand back IMMEDIATELY — do NOT try to finish the whole task, that is the cheap worker's job. Find the REAL root cause (almost always a different command/flag/env or a wholly different approach, NOT another identical edit), apply the smallest fix that unblocks, verify it works, then the MOMENT the worker can take the next concrete step, output the sentinel on its own line: RALPH_PRIME_HANDBACK: <one-line summary of what you fixed + the worker's next step>. You have a hard budget of ${OH_PRIME_MAX_ROUNDS} rounds but the GOAL is to use as FEW as possible (ideally 2-4). Every round you hold control is expensive — hand back early, do not keep working just because rounds remain."
  oh_post_turn "$base" "$conv_id" "$briefing" || true
  OH_PRIME_ACTIVE=1
  OH_PRIME_ROUNDS=0
  OH_SPIRAL_DECLARED=0
  oh_bump_takeover "$kind"   # surface this in-iter takeover to state.json (2026-06-10)
  log "Oracle Prime takeover ($kind): switched to '$prime'; in-iter detection suspended"
  return 0
}

# oh_prime_handback <base> <conv_id> <worker_profile> <reason>: switch back to
# the Worker profile, inject the resume briefing, reset the spiral tracker, and
# re-enable detection. A failed switch is logged but does NOT abort (§4.4).
oh_prime_handback() {
  local base="$1" conv_id="$2" worker="$3" reason="$4" briefing
  oh_switch_profile "$base" "$conv_id" "$worker" \
    || log "handback switch_profile failed (continuing; next turn still under prime)"
  briefing="Oracle Prime has handed control back to you. What changed: ${reason}. You are the worker again — continue this iteration from here with the next concrete step toward finishing the task."
  oh_post_turn "$base" "$conv_id" "$briefing" || true
  OH_PRIME_ACTIVE=0
  OH_PRIME_ROUNDS=0
  oh_spiral_reset
  oh_progress_reset
  log "Oracle Prime handback: switched back to '$worker'; in-iter detection re-enabled"
  return 0
}

# oh_progress_feed <events_json> <workspace>: fold a fetched events blob into the
# semantic progress-stall tracker (2026-06-10). Returns 0 (and sets
# OH_PROGRESS_STALL_COUNT >= OH_PROGRESS_STALL_ROUNDS) when the worker has run
# OH_PROGRESS_STALL_ROUNDS action-bearing rounds in a row with NO git-worktree
# change and NO MCP/Marionette tool call — i.e. it is busy but going nowhere.
# Returns 1 otherwise. Progress on EITHER axis (git delta OR an MCP call) resets
# the counter, so legitimate E2E work (Marionette screenshots, no git change) is
# never falsely flagged, and a real edit (git delta, no MCP) is never flagged.
oh_progress_feed() {
  local events="$1" ws="$2" actions mcp_hits fp
  # Did this round contain any agent action at all? (broad — includes MCP.)
  actions="$(printf '%s' "$events" | jq -r "$OH_PROGRESS_JQ" 2>/dev/null | grep -c .)"
  [[ "$actions" =~ ^[0-9]+$ ]] || actions=0
  (( actions == 0 )) && return 1   # a quiet round (no actions) is not a stall round
  # MCP / external-tool progress this round?
  mcp_hits="$(printf '%s' "$events" | jq -r "$OH_PROGRESS_JQ" 2>/dev/null | grep -c '^mcp$')"
  [[ "$mcp_hits" =~ ^[0-9]+$ ]] || mcp_hits=0
  # Git-worktree progress since we last looked?
  fp="$(oh_worktree_fingerprint "$ws")"
  if [[ -z "$OH_PROGRESS_LAST_FP" ]]; then
    OH_PROGRESS_LAST_FP="$fp"   # first observation — establish baseline, no verdict
    return 1
  fi
  if (( mcp_hits > 0 )) || [[ "$fp" != "$OH_PROGRESS_LAST_FP" ]]; then
    # Real progress on at least one axis → reset the stall run.
    OH_PROGRESS_LAST_FP="$fp"
    OH_PROGRESS_STALL_COUNT=0
    return 1
  fi
  # Action-bearing round, but no git change and no MCP call → a stall round.
  OH_PROGRESS_STALL_COUNT=$(( OH_PROGRESS_STALL_COUNT + 1 ))
  if (( OH_PROGRESS_STALL_COUNT >= OH_PROGRESS_STALL_ROUNDS )); then
    log "semantic progress stall: ${OH_PROGRESS_STALL_COUNT} action rounds with no git/MCP delta (>= ${OH_PROGRESS_STALL_ROUNDS})"
    return 0
  fi
  return 1
}

# oh_progress_advisory <base> <conv_id>: the no-progress nudge (used when Prime
# is disabled/unresolved). Injects a one-shot "you're busy but not changing
# anything" user-turn, then marks injected so we advise once per iter.
oh_progress_advisory() {
  local base="$1" conv_id="$2" msg
  msg="You have made several tool calls in a row but the repository has not changed and you have not interacted with any app/emulator (no MCP tool call). You are busy but not making progress. STOP repeating your current approach: re-read the task, check whether a build/command actually needs to run, fix the real blocker (a different command, flag, environment, or a fresh connection), and then make a concrete change. If you are blocked on something a human must resolve, emit RALPH_QUESTION with the specific blocker."
  oh_post_turn "$base" "$conv_id" "$msg" || true
  OH_PROGRESS_INJECTED=1
  OH_PROGRESS_STALL_COUNT=0
}

# oh_progress_on_stall <base> <conv_id>: decide what to do when a semantic stall
# is declared. Hand to Prime when enabled AND a Prime profile resolves (same as a
# same-action spiral); otherwise the one-shot advisory. Advises at most once per
# iter when Prime is unavailable, to avoid nagging every round.
oh_progress_on_stall() {
  local base="$1" conv_id="$2"
  if [[ "$OH_PRIME_ENABLED" == "true" && -n "$OH_PRIME_PROFILE" && "$OH_PRIME_PROFILE" != "null" ]]; then
    oh_prime_takeover "$base" "$conv_id" "$OH_PRIME_PROFILE" "no git/MCP progress for ${OH_PROGRESS_STALL_ROUNDS} action rounds" "progress_stall" || true
    oh_progress_reset
  elif (( OH_PROGRESS_INJECTED == 0 )); then
    log "semantic stall declared but Prime disabled/unresolved — one-shot advisory"
    oh_progress_advisory "$base" "$conv_id"
  else
    OH_PROGRESS_STALL_COUNT=0   # already advised this iter; just reset and keep going
  fi
}

# oh_prime_on_spiral <base> <conv_id> <signature>: decide what to do when a
# spiral is declared. Takeover when Prime is enabled AND a Prime profile
# resolves; otherwise the pre-Prime advisory. (Disabled-parity is covered by T6.)
oh_prime_on_spiral() {
  local base="$1" conv_id="$2" sig="$3"
  if [[ "$OH_PRIME_ENABLED" == "true" && -n "$OH_PRIME_PROFILE" && "$OH_PRIME_PROFILE" != "null" ]]; then
    oh_prime_takeover "$base" "$conv_id" "$OH_PRIME_PROFILE" "$sig" "spiral" || true
  else
    log "spiral declared but Prime disabled/unresolved — advisory fallback"
    oh_prime_advisory "$base" "$conv_id" "$sig"
  fi
}

# oh_prime_check_handback <assistant_text>: echo the handback summary + return 0
# iff the text contains the RALPH_PRIME_HANDBACK: sentinel; else return 1. Unlike
# the terminal markers, this may appear mid-message and does NOT end the iter.
oh_prime_check_handback() {
  local text="$1" line
  line="$(printf '%s' "$text" | grep -E "$OH_HANDBACK_RE" | tail -n1)"
  [[ -z "$line" ]] && return 1
  printf '%s\n' "$(printf '%s' "$line" | sed -E 's/.*RALPH_PRIME_HANDBACK:[[:space:]]*//')"
  return 0
}

# oh_prime_note_rounds <events_json>: add the count of countable agent action
# events in a fetched blob to OH_PRIME_ROUNDS (backstop accounting, §4.3). Reuses
# OH_SPIRAL_JQ so "rounds" means the same agent-action events the detector sees.
oh_prime_note_rounds() {
  local events="$1" n
  n="$(printf '%s' "$events" | jq -r "$OH_SPIRAL_JQ" 2>/dev/null | grep -c .)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  OH_PRIME_ROUNDS=$(( OH_PRIME_ROUNDS + n ))
}

# oh_prime_should_backstop: return 0 iff Prime is driving AND has run its hard
# rounds cap without emitting the handback sentinel → force a handback (§4.3).
oh_prime_should_backstop() {
  [[ "${OH_PRIME_ACTIVE:-0}" == "1" ]] || return 1
  (( OH_PRIME_ROUNDS >= OH_PRIME_MAX_ROUNDS )) && return 0
  return 1
}

# -------- Zero-tool-call wedge detector (PRD §4.1, T4) --------
# oh_count_actions <events_json>: number of countable agent ActionEvents in a
# fetched blob. Reuses OH_SPIRAL_JQ so "action" means exactly what the spiral
# detector counts (file/shell/url-bearing tool calls). Pure — no I/O.
oh_count_actions() {
  local n
  n="$(printf '%s' "$1" | jq -r "$OH_SPIRAL_JQ" 2>/dev/null | grep -c .)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  printf '%s\n' "$n"
}

# oh_count_agent_messages <events_json>: number of assistant MessageEvents (text
# replies) from the agent in a fetched blob. Mirrors the new_text selection in
# oh_poll_loop but counts the EVENTS, not the text chunks. Pure — no I/O.
oh_count_agent_messages() {
  local n
  n="$(printf '%s' "$1" | jq -r '
    (.items // .events // [])[]
    | select((.source // "") == "agent" and (.kind // "") == "MessageEvent")
    | select((.llm_message.role // "") == "assistant")
    | 1' 2>/dev/null | grep -c .)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  printf '%s\n' "$n"
}

# oh_idle_marker <action_count> <message_count>: classify WHY the idle timeout
# fired (PRD §4.1). If the turn produced >=1 assistant MessageEvent but ZERO
# countable agent ActionEvents, that is the non-tool-caller wedge signature
# (model replied with prose, never tool-called) → emit the specific marker so
# the failure is legible instead of a generic "idle timeout". ZERO of BOTH (or
# any actions at all) → keep the generic "idle timeout": that is a genuine
# hang/network case, not a capability problem. Pure — no I/O.
oh_idle_marker() {
  local actions="${1:-0}" messages="${2:-0}"
  [[ "$actions"  =~ ^[0-9]+$ ]] || actions=0
  [[ "$messages" =~ ^[0-9]+$ ]] || messages=0
  if (( actions == 0 && messages > 0 )); then
    printf '%s\n' "RALPH_BLOCKED: model emitted a reply but no tool call (not agentic-capable?) — see capability probe"
  else
    printf '%s\n' "RALPH_BLOCKED: idle timeout"
  fi
}

# -------- Context-overflow ErrorEvent classification (PRD §4.2, T5) --------
# Context-window-overflow signatures, matched case-insensitively as substrings
# against the ErrorEvent body (PRD §4.2). All-lowercase here because the
# classifier lowercases the body before matching.
OH_CTX_OVERFLOW_RE='maximum context length|context_length_exceeded|context window|too many tokens|prompt is too long|reduce the length'

# oh_extract_error_text <events_json>: dump every ErrorEvent item from a fetched
# blob as compact JSON, one per line. We match signatures against the WHOLE
# event object (not a single guessed field) so the classification is robust to
# schema variation in where the provider error text lands. Pure — no I/O.
oh_extract_error_text() {
  printf '%s' "$1" | jq -c '
    (.items // .events // [])[] | select((.kind // "") == "ErrorEvent")' 2>/dev/null
}

# oh_error_marker <error_text> <model>: classify an ErrorEvent body. A
# context-window-overflow signature → a specific, human-readable RALPH_BLOCKED
# marker (PRD §4.2). NO truncation, NO summarization (NG1) — we only message it.
# Everything else stays the generic retryable RALPH_API_OFFLINE marker so the
# existing transient-retry behaviour is unchanged (regression intact). The
# HTTP-400+context case is matched as "contains 400 AND contains context".
# Pure — no I/O.
oh_error_marker() {
  local text="${1:-}" model="${2:-}" lc
  [[ -n "$model" && "$model" != "null" ]] || model="the configured model"
  lc="$(printf '%s' "$text" | tr '[:upper:]' '[:lower:]')"
  if printf '%s' "$lc" | grep -Eq "$OH_CTX_OVERFLOW_RE" \
     || { printf '%s' "$lc" | grep -q '400' && printf '%s' "$lc" | grep -q 'context'; }; then
    printf '%s\n' "RALPH_BLOCKED: context too long for model $model — the system prompt + rules + history exceeded its context window"
  else
    printf '%s\n' "RALPH_API_OFFLINE: ErrorEvent in stream"
  fi
}

# -------- PER_ROLE_CASCADE (Phase 2) — marker emit + capability classifier ----
# _oh_pl_emit <marker>: the SINGLE chokepoint every poll-loop exit routes its
# terminal marker through. Records it in OH_TURN_MARKER (so the cascade driver
# can inspect WHY the turn ended without re-parsing stdout) AND echoes it to
# stdout exactly as before (the driver's `grep | tail -1` still sees it). Keeping
# the echo means a non-cascade install is byte-for-byte unchanged.
_oh_pl_emit() { OH_TURN_MARKER="$1"; echo "$1"; }

# oh_marker_is_capability_fail <marker>: return 0 iff this marker means "the
# CURRENT model is the wrong tool / is failing" — i.e. a cascade to the next
# fallback profile is the right move. Triggers (per the agreed Phase-2 design):
#   * non-tool-caller wedge  — "model emitted a reply but no tool call"
#   * context-too-long       — the model's context window was exceeded
#   * ErrorEvent / API offline — a provider error surfaced mid-turn for THIS model
# A clean RALPH_ITER_OK / RALPH_ALL_DONE / RALPH_QUESTION / a human-blocked
# RALPH_BLOCKED (jwt/branch/etc.) is NOT a capability failure — the cascade must
# never mask a genuine human-gating or success signal. Pure — no I/O.
oh_marker_is_capability_fail() {
  local m="$1"
  case "$m" in
    *"no tool call"*)               return 0 ;;  # non-agentic-capable wedge
    *"context too long for model"*) return 0 ;;  # context-window overflow
    "RALPH_API_OFFLINE:"*)          return 0 ;;  # provider/model error this turn
    *) return 1 ;;
  esac
}

# -------- PER_ROLE_CASCADE (Phase 2.1) — cooldowns (ported from Homer) ----------
# Homer's multi-provider cascade persists a cooldown for a quota'd / wedged model
# so it stays SKIPPED across iterations instead of being re-hammered every turn
# (homer_runner.py _classify_error + _save_cooldowns; homer_cooldowns.sh). We port
# that here, keyed by saved-profile NAME (the OH runner switches by NAME, not by
# endpoint|model). Two files, merged on read (longest `until` wins), written to
# both — IDENTICAL policy to Homer's shared-global + per-project split:
#   * SHARED  ~/.openhands/cooldowns.json   — quota is account-wide, true for every
#                                             project, so it's global (matches
#                                             Homer's ~/.homer/cooldowns.json).
#   * PROJECT <workspace>/.ralph/cooldowns.json — local inspection / back-compat.
# Shape (keyed by "profile:<name>"):
#   { "profile:<name>": {"until": <epoch>, "reason": "quota"|"wedge", "label": "<name>"} }
# Durations (match Homer + your 24h→5h change): quota=5h, wedge=20m (a wedge is
# payload-specific & may clear, so SHORT — just long enough to skip it this iter).
OH_COOLDOWN_QUOTA_SEC="${OH_COOLDOWN_QUOTA_SEC:-18000}"   # 5h  (was 24h; matches the global change)
OH_COOLDOWN_WEDGE_SEC="${OH_COOLDOWN_WEDGE_SEC:-1200}"    # 20m (matches Homer wedge_min default)

# oh_cooldowns_global_path / oh_cooldowns_project_path: the two state files.
oh_cooldowns_global_path()  { printf '%s/cooldowns.json' "${OPENHANDS_HOME:-$HOME/.openhands}"; }
oh_cooldowns_project_path() { printf '%s/.ralph/cooldowns.json' "${WORKSPACE:-.}"; }

# oh_classify_marker_reason <marker>: map a turn's terminal marker to a cooldown
# reason, mirroring Homer's _classify_error taxonomy (quota|wedge|transient|none).
#   quota     — 429 / rate-limit / quota / insufficient-balance / GLM 1302-1313.
#               COOL the profile (5h) — it's out of budget, skip it going forward.
#   wedge     — non-tool-call wedge OR context-overflow OR read/connect timeout.
#               COOL the profile SHORT (20m) — payload-specific, may clear.
#   transient — 5xx server error. NO cooldown (Homer same-target-retries these).
#   none      — anything else (success/human-gate/permanent) — NO cooldown.
# Pure (string match only). Echoes the reason word.
oh_classify_marker_reason() {
  local m="$1" low
  low="$(printf '%s' "$m" | tr '[:upper:]' '[:lower:]')"
  # quota — strongest signal first (body wins over a bare status, as in Homer).
  case "$low" in
    *" 429"*|*"http 429"*|*"rate limit"*|*"rate_limit"*|*quota*|\
    *"insufficient balance"*|*"usage limit"*|*concurrency*)
      printf 'quota'; return 0 ;;
  esac
  # GLM z.ai numeric quota/concurrency codes 1302..1313 (same family as Homer).
  if printf '%s' "$m" | grep -Eq '\b(130[2-9]|131[0-3])\b'; then
    printf 'quota'; return 0
  fi
  # wedge — non-tool-call / context-overflow / timeout (model hung or wrong tool).
  case "$low" in
    *"no tool call"*|*"context too long for model"*|*"timed out"*|*timeout*|\
    *"connection refused"*|*"connection reset"*)
      printf 'wedge'; return 0 ;;
  esac
  # transient — 5xx server error: retryable, NO cooldown (Homer policy).
  case "$low" in
    *" 500"*|*" 502"*|*" 503"*|*" 504"*|*"http 5"*) printf 'transient'; return 0 ;;
  esac
  printf 'none'
}

# oh_cooldown_active <profile>: return 0 iff <profile> is currently cooling in
# EITHER state file (merged: a hit in either means skip). Tolerant — a missing or
# corrupt file is "not cooling" (a flaky cooldown file must never wedge an iter,
# same guarantee Homer makes in _read_cooldowns_file).
oh_cooldown_active() {
  local prof="$1" g p
  g="$(oh_cooldowns_global_path)"; p="$(oh_cooldowns_project_path)"
  python3 - "$prof" "$g" "$p" <<'PYEOF' 2>/dev/null
import json, sys, time
prof, gpath, ppath = sys.argv[1], sys.argv[2], sys.argv[3]
key = f"profile:{prof}"
now = time.time()
def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}
until = 0.0
for d in (load(gpath), load(ppath)):
    v = d.get(key)
    if isinstance(v, dict):
        try:
            until = max(until, float(v.get("until") or 0))
        except (TypeError, ValueError):
            pass
sys.exit(0 if until > now else 1)
PYEOF
}

# oh_cooldown_set <profile> <reason>: persist a cooldown for <profile> to BOTH
# state files (mirrors Homer's _save_cooldowns: per-project for inspection, global
# so a sibling project skips the same dead account). Merge-on-write — never clobber
# another key, and a longer existing `until` wins (never un-cool early). Duration
# is reason-driven: quota=5h, wedge=20m, anything else is a no-op.
oh_cooldown_set() {
  local prof="$1" reason="$2" secs=0
  case "$reason" in
    quota) secs="$OH_COOLDOWN_QUOTA_SEC" ;;
    wedge) secs="$OH_COOLDOWN_WEDGE_SEC" ;;
    *)     return 0 ;;   # transient/none → no cooldown (Homer policy)
  esac
  local g p
  g="$(oh_cooldowns_global_path)"; p="$(oh_cooldowns_project_path)"
  mkdir -p "$(dirname "$g")" "$(dirname "$p")" 2>/dev/null || true
  python3 - "$prof" "$reason" "$secs" "$g" "$p" <<'PYEOF' 2>/dev/null || true
import json, os, sys, tempfile, time
prof, reason, secs, gpath, ppath = sys.argv[1:6]
key = f"profile:{prof}"
until = time.time() + float(secs)
entry = {"until": until, "reason": reason, "label": prof}
def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}
def merge_write(path):
    d = load(path)
    cur = d.get(key)
    # Longest `until` wins — never shorten an existing (possibly longer) cooldown.
    if isinstance(cur, dict):
        try:
            if float(cur.get("until") or 0) >= until:
                return
        except (TypeError, ValueError):
            pass
    d[key] = entry
    tmp = tempfile.NamedTemporaryFile("w", dir=os.path.dirname(path) or ".",
                                      delete=False, encoding="utf-8")
    try:
        json.dump(d, tmp, indent=2); tmp.flush(); os.fsync(tmp.fileno()); tmp.close()
        os.replace(tmp.name, path)
    except Exception:
        try: os.unlink(tmp.name)
        except OSError: pass
        raise
for pth in (gpath, ppath):
    try: merge_write(pth)
    except Exception: pass
PYEOF
}

# -------- Poll the event stream until a marker / error / timeout --------
oh_poll_loop() {
  local base="$1" conv_id="$2" poll="$3" idle_timeout="$4" total_timeout="$5" model="${6:-}"
  local start_ts idle_at now events count new_text maxts marker assistant_buf=""
  # §4.1 wedge accounting: cumulative over THIS turn (one poll loop = one turn).
  local oh_actions_seen=0 oh_messages_seen=0
  start_ts="$(date +%s)"; idle_at="$start_ts"
  local last_iso; last_iso="$(oh_now_iso)"
  # API-CALL LIVENESS HEARTBEAT (2026-06-07): a long, quiet agent turn makes
  # $ITER_LOG stop growing, which the outer _loop_inner.sh hang-watchdog can
  # mistake for a deadlock and kill mid-turn. Emit a periodic liveness line to
  # stderr (-> agent.log). Independent of --verbose. Override OH_POLL_HEARTBEAT_SEC.
  local oh_hb_every="${OH_POLL_HEARTBEAT_SEC:-20}"
  local oh_hb_last="$start_ts"
  while :; do
    now="$(date +%s)"
    if (( now - start_ts > total_timeout )); then _oh_pl_emit "RALPH_BLOCKED: total timeout"; return 0; fi
    # §4.1: at idle timeout, classify the wedge — prose-without-tool-call gets a
    # specific "not agentic-capable" marker; a true no-output hang stays generic.
    if (( now - idle_at  > idle_timeout  )); then
      _oh_pl_emit "$(oh_idle_marker "$oh_actions_seen" "$oh_messages_seen")"; return 0
    fi
    # Liveness heartbeat to stderr while waiting on a (possibly quiet) turn.
    if (( now - oh_hb_last >= oh_hb_every )); then
      printf '[oh-runner] waiting on agent turn (%ss idle, %ss elapsed)\n' \
        "$((now - idle_at))" "$((now - start_ts))" >&2
      oh_hb_last="$now"
    fi

    if ! oh_curl GET "$base/api/v1/conversation/$conv_id/events/search?sort_order=TIMESTAMP&limit=100&timestamp__gte=$last_iso" ""; then
      _oh_pl_emit "RALPH_API_OFFLINE: events poll curl failed"; return 0
    fi
    # oh_check_status echoes its own marker to stdout on a non-2xx; capture it so
    # the cascade driver can see it in OH_TURN_MARKER, then re-emit unchanged.
    local _cs_out _cs_rc
    _cs_out="$(oh_check_status "events-poll")"; _cs_rc=$?
    if (( _cs_rc != 0 )); then OH_TURN_MARKER="$_cs_out"; [[ -n "$_cs_out" ]] && echo "$_cs_out"; return 0; fi

    events="$OH_BODY"
    # API returns {"items":[...]} (not "events"). Support both for resilience.
    count="$(printf '%s' "$events" | jq '(.items // .events // []) | length' 2>/dev/null || echo 0)"
    [[ "$count" =~ ^[0-9]+$ ]] || count=0

    if (( count > 0 )); then
      idle_at="$(date +%s)"

      # §4.1 wedge accounting: tally agent ActionEvents + assistant MessageEvents
      # seen so far this turn, so the idle-timeout branch can tell "replied but
      # never tool-called" (non-tool-caller wedge) from a true no-output hang.
      oh_actions_seen=$(( oh_actions_seen + $(oh_count_actions "$events") ))
      oh_messages_seen=$(( oh_messages_seen + $(oh_count_agent_messages "$events") ))

      # Error events: a context-window-overflow body gets a SPECIFIC, legible
      # RALPH_BLOCKED marker (PRD §4.2, T5); any other ErrorEvent stays the
      # generic transient RALPH_API_OFFLINE the driver already retries.
      if printf '%s' "$events" | jq -e '(.items // .events // [])[] | select(.kind=="ErrorEvent")' >/dev/null 2>&1; then
        _oh_pl_emit "$(oh_error_marker "$(oh_extract_error_text "$events")" "$model")"; return 0
      fi

      # Stream assistant text from MessageEvent (source=agent, llm_message.role=assistant).
      new_text="$(printf '%s' "$events" | jq -r '
        (.items // .events // [])[] |
        select(.source=="agent" and .kind=="MessageEvent") |
        select(.llm_message.role=="assistant") |
        .llm_message.content[]? |
        select(.type=="text") |
        .text' 2>/dev/null)"
      if [[ -n "$new_text" ]]; then
        printf '%s\n' "$new_text"
        assistant_buf="${assistant_buf}${new_text}"$'\n'
      fi

      # Advance the cursor to the server's max timestamp (server is authoritative).
      maxts="$(printf '%s' "$events" | jq -r '[(.items // .events // [])[].timestamp // empty] | max // empty' 2>/dev/null)"
      [[ -n "$maxts" && "$maxts" != "null" ]] && last_iso="$maxts"

      # Oracle Prime in-iter spiral handling (§4.1–4.3). T4 detects the spiral;
      # T5 acts on it: takeover via switch_profile, then handback on the
      # RALPH_PRIME_HANDBACK: sentinel or the prime_max_rounds backstop.
      if [[ "${OH_PRIME_ACTIVE:-0}" == "1" ]]; then
        # Prime is driving: detection is suspended (Prime may legitimately repeat
        # a diagnostic command). Account rounds, then watch for an explicit
        # handback or the max-rounds backstop.
        oh_prime_note_rounds "$events"
        local hb=""
        if [[ -n "$new_text" ]] && hb="$(oh_prime_check_handback "$new_text")"; then
          oh_prime_handback "$base" "$conv_id" "$OH_WORKER_PROFILE" "$hb"
        elif oh_prime_should_backstop; then
          oh_prime_handback "$base" "$conv_id" "$OH_WORKER_PROFILE" \
            "max-rounds backstop (${OH_PRIME_MAX_ROUNDS} rounds) — Prime did not emit a handback sentinel"
        fi
      elif [[ "$OH_SPIRAL_DECLARED" != "1" ]]; then
        if oh_spiral_feed "$events"; then
          oh_prime_on_spiral "$base" "$conv_id" "$OH_SPIRAL_LAST_SIG"
        # Semantic progress-stall (2026-06-10): only check when no same-action
        # spiral fired this round (a same-action spiral is the stronger signal
        # and already handled). Catches "busy but going nowhere" — lots of
        # DIFFERENT actions, no git change, no MCP call.
        elif oh_progress_feed "$events" "$OH_PROGRESS_WS"; then
          oh_progress_on_stall "$base" "$conv_id"
        fi
      fi

      if marker="$(oh_detect_marker "$assistant_buf")"; then
        _oh_pl_emit "$marker"; return 0
      fi
    fi
    sleep "$poll"
  done
}

# -------- main --------
oh_main() {
  local PROMPT_FILE="" WORKSPACE="" CONFIG="" IDLE_TIMEOUT=300 TOTAL_TIMEOUT=1800
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --prompt-file)      PROMPT_FILE="$2"; shift 2 ;;
      --workspace)        WORKSPACE="$2"; shift 2 ;;
      --idle-timeout-sec) IDLE_TIMEOUT="$2"; shift 2 ;;
      --total-timeout-sec) TOTAL_TIMEOUT="$2"; shift 2 ;;
      --config)           CONFIG="$2"; shift 2 ;;
      --verbose)          OH_VERBOSE=1; shift ;;
      -h|--help)          sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; return 0 ;;
      *) err "unknown flag: $1"; return 2 ;;
    esac
  done

  [[ -n "$PROMPT_FILE" ]] || { err "--prompt-file is required"; return 2; }
  [[ -f "$PROMPT_FILE" ]] || { err "prompt file not found: $PROMPT_FILE"; return 2; }
  [[ -n "$WORKSPACE" ]]   || { err "--workspace is required"; return 2; }
  [[ -d "$WORKSPACE" ]]   || { err "workspace dir not found: $WORKSPACE"; return 2; }
  [[ -n "$CONFIG" ]]      || CONFIG="$WORKSPACE/.ralph/config.json"
  [[ -f "$CONFIG" ]]      || { err "config not found: $CONFIG"; return 2; }
  command -v jq >/dev/null || { err "jq required for openhands-conversation runner"; return 2; }

  local base prof repo branch conv_id poll jwt_env sys_suffix state_file
  base="$(jq -r '.runner.openhands.base_url // empty' "$CONFIG")"
  prof="$(jq -r '.runner.openhands.profile_name // empty' "$CONFIG")"
  repo="$(jq -r '.runner.openhands.selected_repository // empty' "$CONFIG")"
  branch="$(jq -r '.runner.openhands.selected_branch // empty' "$CONFIG")"
  conv_id="$(jq -r '.runner.openhands.conversation_id // empty' "$CONFIG")"
  poll="$(jq -r '.runner.openhands.poll_interval_sec // 2' "$CONFIG")"
  jwt_env="$(jq -r '.runner.openhands.jwt_env // "RALPH_OH_JWT"' "$CONFIG")"
  sys_suffix="$(jq -r '.runner.openhands.system_message_suffix // empty' "$CONFIG")"
  state_file="$WORKSPACE/.ralph/state.json"
  OH_STATE_FILE="$state_file"   # in-iter takeover counters write here (2026-06-10)
  [[ "$poll" =~ ^[0-9]+$ ]] || poll=2

  # Workspace for the semantic progress-stall git fingerprint (2026-06-10).
  OH_PROGRESS_WS="$WORKSPACE"
  # Semantic-stall threshold: action rounds with no git/MCP delta before we act.
  # Reads oracle_prime.progress_stall_rounds (// 4), env override still wins for tests.
  if [[ -z "${OH_PROGRESS_STALL_ROUNDS_ENV_SET:-}" ]]; then
    OH_PROGRESS_STALL_ROUNDS="$(jq -r '.oracle_prime.progress_stall_rounds // 4' "$CONFIG" 2>/dev/null)"
    [[ "$OH_PROGRESS_STALL_ROUNDS" =~ ^[0-9]+$ ]] || OH_PROGRESS_STALL_ROUNDS=4
    (( OH_PROGRESS_STALL_ROUNDS < 2 )) && OH_PROGRESS_STALL_ROUNDS=2
  fi

  # In-iter spiral threshold (§4.1/§6). Default 3; clamp to a min of 2 so an
  # edit-twice-in-a-row never trips it. Absent on configs that predate Oracle
  # Prime — the // 3 default covers them with zero migration.
  OH_SPIRAL_THRESHOLD="$(jq -r '.oracle_prime.spiral_threshold // 3' "$CONFIG" 2>/dev/null)"
  [[ "$OH_SPIRAL_THRESHOLD" =~ ^[0-9]+$ ]] || OH_SPIRAL_THRESHOLD=3
  (( OH_SPIRAL_THRESHOLD < 2 )) && OH_SPIRAL_THRESHOLD=2
  oh_spiral_reset
  oh_progress_reset

  # Oracle Prime takeover/handback config (§4.2/§4.3/§6, T5). Capture the Worker
  # profile NAME NOW — `prof` is resolved to a full model string below, but
  # switch_profile takes a saved profile NAME, not a model id. The Prime profile
  # is resolved per §4.5 by the supervisor/init and persisted as profile_name.
  OH_WORKER_PROFILE="$prof"

  # PER_ROLE_CASCADE (Phase 2) — load the WORKER fallback cascade (ordered saved
  # profile NAMEs). On a model-capability failure (can't tool-call / ErrorEvent /
  # context-overflow) the runner switch_profiles to the next NAME and re-sends the
  # same turn, until one makes progress or the list is exhausted. NAMEs (not model
  # ids) — switch_profile resolves base_url/api_key server-side, same as Prime.
  OH_WORKER_FALLBACKS=()
  OH_CASCADE_IDX=0
  while IFS= read -r _fb; do
    [[ -n "$_fb" && "$_fb" != "null" ]] && OH_WORKER_FALLBACKS+=("$_fb")
  done < <(jq -r '(.runner.openhands.fallback_profiles // [])[]' "$CONFIG" 2>/dev/null)
  if (( ${#OH_WORKER_FALLBACKS[@]} > 0 )); then
    log "worker cascade: ${#OH_WORKER_FALLBACKS[@]} fallback profile(s) configured: ${OH_WORKER_FALLBACKS[*]}"
  fi

  OH_PRIME_ENABLED="$(jq -r '.oracle_prime.enabled // false' "$CONFIG" 2>/dev/null)"
  [[ "$OH_PRIME_ENABLED" == "true" ]] || OH_PRIME_ENABLED="false"
  OH_PRIME_PROFILE="$(jq -r '.oracle_prime.profile_name // empty' "$CONFIG" 2>/dev/null)"
  OH_PRIME_MAX_ROUNDS="$(jq -r '.oracle_prime.prime_max_rounds // 8' "$CONFIG" 2>/dev/null)"
  [[ "$OH_PRIME_MAX_ROUNDS" =~ ^[0-9]+$ ]] || OH_PRIME_MAX_ROUNDS=8
  OH_PRIME_ACTIVE=0
  OH_PRIME_ROUNDS=0

  # Loop-level Prime RESCUE (§4.6 / §4.7.2, T6b). When the driver dispatches a
  # single-shot loop-level rescue it exports OH_RESCUE_PROFILE — start THIS
  # conversation under the Prime profile from round 1, and SUPPRESS in-iter
  # takeover detection (Prime is ALREADY the worker, so there is nothing to "take
  # over" to — a takeover-during-takeover would be nonsensical). A no-op when
  # unset, so the normal worker path is byte-for-byte unchanged.
  OH_RESCUE_PROFILE="${OH_RESCUE_PROFILE:-}"
  if [[ -n "$OH_RESCUE_PROFILE" && "$OH_RESCUE_PROFILE" != "null" ]]; then
    log "loop-level Prime RESCUE: starting under profile '$OH_RESCUE_PROFILE'; in-iter detection suppressed"
    prof="$OH_RESCUE_PROFILE"
    OH_PRIME_ENABLED="false"
  fi

  # Resolve the JWT via the configured env var name (bash-3.2-safe indirection).
  if [[ ! "$jwt_env" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "RALPH_BLOCKED: invalid jwt_env name in config"; return 0
  fi
  eval "OH_JWT=\${$jwt_env:-}"
  if [[ -z "$OH_JWT" ]]; then
    echo "RALPH_BLOCKED: $jwt_env not set"; return 0
  fi
  [[ -n "$base" ]] || { echo "RALPH_BLOCKED: runner.openhands.base_url not set"; return 0; }

  # Resolve profile name → full LiteLLM model string.
  # stream-start passes llm_model directly to the sandbox; the sandbox uses it
  # as a bare LiteLLM identifier, NOT a profile key. So "sonnet" → BadRequestError.
  # We must resolve it to the full model string (e.g. "openai/cp/claude-sonnet-4-7").
  if [[ -n "$prof" && "$prof" != "null" ]]; then
    local settings_body
    if oh_curl GET "$base/api/v1/settings" "" 2>/dev/null; then
      settings_body="$OH_BODY"
    fi
    if [[ -n "$settings_body" ]]; then
      local resolved_model
      resolved_model="$(printf '%s' "$settings_body" | python3 -c "
import json,sys
d=json.load(sys.stdin)
profiles=d.get('llm_profiles',{}).get('profiles',{})
p=profiles.get('$prof',{})
m=p.get('model','')
print(m)
" 2>/dev/null)"
      if [[ -n "$resolved_model" && "$resolved_model" != "null" ]]; then
        log "resolved profile '$prof' → model '$resolved_model'"
        prof="$resolved_model"
      else
        log "WARN: profile '$prof' not found in user settings; will pass as-is and rely on server default"
        prof=""  # fall back to server default
      fi
    else
      log "WARN: could not fetch user settings for profile resolution; passing profile name as-is"
    fi
  fi

  local prompt full_suffix
  prompt="$(cat "$PROMPT_FILE")"
  full_suffix="$(oh_build_system_suffix "$sys_suffix")"

  if [[ -z "$conv_id" || "$conv_id" == "null" ]]; then
    oh_create_conversation "$base" "$repo" "$branch" "$prof" "$full_suffix" "$prompt" "$WORKSPACE" "$CONFIG" "$state_file" || return 0
    conv_id="$OH_CONV_ID"
  else
    # Resume an existing conversation. On 5xx (API_OFFLINE), clear the
    # conversation_id so the next iter creates a fresh conversation instead of
    # retrying the same broken sandbox.
    if ! oh_send_message "$base" "$conv_id" "$prompt"; then
      if [[ "$OH_HTTP_STATUS" =~ ^5 ]]; then
        log "WARN: send-message 5xx on resume — clearing conversation_id to force fresh start"
        local tmp; tmp="$(mktemp)"
        jq '.runner.openhands.conversation_id = null' "$CONFIG" >"$tmp" && mv "$tmp" "$CONFIG"
        if [[ -f "$state_file" ]]; then
          tmp="$(mktemp)"
          jq '.runner_conversation_id = null' "$state_file" >"$tmp" && mv "$tmp" "$state_file"
        fi
      fi
      return 0
    fi
  fi

  # First turn (primary worker profile already streaming in this conversation).
  oh_poll_loop "$base" "$conv_id" "$poll" "$IDLE_TIMEOUT" "$TOTAL_TIMEOUT" "$prof"

  # PER_ROLE_CASCADE (Phase 2) — if the primary worker turn ended in a model-
  # CAPABILITY failure (not a human-gate / success) AND fallbacks remain AND
  # we're not in a loop-level Prime RESCUE (where the worker IS Prime), advance
  # through the cascade: switch_profile to the next NAME, re-send the SAME turn,
  # re-poll. Stop at the first turn that does NOT end in a capability failure
  # (success, question, blocked-by-human, etc.) — the driver's `grep | tail -1`
  # then reads that final marker. If the whole cascade is exhausted, the last
  # turn's marker stands (today's behaviour for the primary).
  if [[ -z "$OH_RESCUE_PROFILE" || "$OH_RESCUE_PROFILE" == "null" ]]; then
    # The profile that just drove the turn (primary first, then each fallback).
    local _failed_prof="$OH_WORKER_PROFILE"
    while oh_marker_is_capability_fail "$OH_TURN_MARKER" \
          && (( OH_CASCADE_IDX < ${#OH_WORKER_FALLBACKS[@]} )); do
      # COOLDOWN (Phase 2.1, ported from Homer): a quota/wedge failure cools the
      # just-failed profile so it's SKIPPED across iters, not re-hammered every
      # turn. transient(5xx)/none → no cooldown (Homer keeps the retry budget).
      local _reason; _reason="$(oh_classify_marker_reason "$OH_TURN_MARKER")"
      if [[ "$_reason" == "quota" || "$_reason" == "wedge" ]]; then
        oh_cooldown_set "$_failed_prof" "$_reason"
        log "worker cascade: cooled '$_failed_prof' (reason=$_reason) — skipped across iters until it clears"
      fi

      # Pick the next fallback that is NOT currently cooling (Homer skips cooled
      # targets when choosing the next hop). Exhaust the list if all are cooling.
      local _next=""
      while (( OH_CASCADE_IDX < ${#OH_WORKER_FALLBACKS[@]} )); do
        local _cand="${OH_WORKER_FALLBACKS[$OH_CASCADE_IDX]}"
        OH_CASCADE_IDX=$(( OH_CASCADE_IDX + 1 ))
        if oh_cooldown_active "$_cand"; then
          log "worker cascade: fallback '$_cand' is cooling — skipping to next"
          continue
        fi
        _next="$_cand"; break
      done
      [[ -n "$_next" ]] || { log "worker cascade: no un-cooled fallback remains — last marker stands"; break; }

      log "worker cascade: primary/fallback failed ($OH_TURN_MARKER) — switching to fallback '$_next' and retrying the same turn"
      if ! oh_switch_profile "$base" "$conv_id" "$_next"; then
        log "worker cascade: switch_profile to '$_next' failed — trying next fallback (if any)"
        _failed_prof="$_next"   # so a switch failure doesn't re-cool the prior profile
        continue
      fi
      # This fallback is now the worker for the rest of the iter; handback (if a
      # later spiral takeover fires) should return HERE, not to the dead primary.
      OH_WORKER_PROFILE="$_next"
      _failed_prof="$_next"
      if ! oh_send_message "$base" "$conv_id" "$prompt"; then
        log "worker cascade: re-send under '$_next' failed — trying next fallback (if any)"
        continue
      fi
      # Reset per-turn spiral/wedge accounting so the fallback gets a clean slate.
      oh_spiral_reset
      oh_progress_reset
      OH_TURN_MARKER=""
      oh_poll_loop "$base" "$conv_id" "$poll" "$IDLE_TIMEOUT" "$TOTAL_TIMEOUT" "$_next"
    done
    # COOLDOWN: if the cascade ENDED on a capability failure (whole list
    # exhausted or all remaining cooled), cool the last profile too so the next
    # iter doesn't lead with a known-dead model.
    if oh_marker_is_capability_fail "$OH_TURN_MARKER"; then
      local _last_reason; _last_reason="$(oh_classify_marker_reason "$OH_TURN_MARKER")"
      if [[ "$_last_reason" == "quota" || "$_last_reason" == "wedge" ]]; then
        oh_cooldown_set "$_failed_prof" "$_last_reason"
        log "worker cascade: cooled final profile '$_failed_prof' (reason=$_last_reason)"
      fi
    fi
  fi
  return 0
}

# Run unless sourced as a library for unit testing.
if [[ "${RALPH_OH_RUNNER_LIB:-0}" != "1" ]]; then
  oh_main "$@"
  exit $?
fi
