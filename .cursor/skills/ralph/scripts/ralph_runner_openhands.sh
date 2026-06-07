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
OH_PRIME_MAX_ROUNDS="${OH_PRIME_MAX_ROUNDS:-12}"  # hard rounds cap per takeover (§4.3)
OH_PRIME_ROUNDS=0                                  # action rounds counted while Prime drives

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

# oh_prime_takeover <base> <conv_id> <prime_profile> <signature>: switch the
# conversation to the Prime profile, inject the takeover briefing, suspend
# detection. On a switch_profile error, degrade to the advisory (§4.4) and
# return 1. On success return 0 with OH_PRIME_ACTIVE=1.
oh_prime_takeover() {
  local base="$1" conv_id="$2" prime="$3" sig="$4" briefing
  if ! oh_switch_profile "$base" "$conv_id" "$prime"; then
    log "takeover switch_profile failed — degrading to advisory"
    oh_prime_advisory "$base" "$conv_id" "$sig"
    return 1
  fi
  briefing="You are now in control of this conversation. The previous (cheaper) worker model spiralled — it repeated the same action ($sig) ${OH_SPIRAL_THRESHOLD}+ times with no progress. Find the REAL root cause: it is almost certainly a different command/flag/env or a wholly different approach, NOT another identical edit. Make the fix, verify it, and only then output the sentinel on its own line: RALPH_PRIME_HANDBACK: <one-line summary of what you fixed>."
  oh_post_turn "$base" "$conv_id" "$briefing" || true
  OH_PRIME_ACTIVE=1
  OH_PRIME_ROUNDS=0
  OH_SPIRAL_DECLARED=0
  log "Oracle Prime takeover: switched to '$prime'; in-iter detection suspended"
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
  log "Oracle Prime handback: switched back to '$worker'; in-iter detection re-enabled"
  return 0
}

# oh_prime_on_spiral <base> <conv_id> <signature>: decide what to do when a
# spiral is declared. Takeover when Prime is enabled AND a Prime profile
# resolves; otherwise the pre-Prime advisory. (Disabled-parity is covered by T6.)
oh_prime_on_spiral() {
  local base="$1" conv_id="$2" sig="$3"
  if [[ "$OH_PRIME_ENABLED" == "true" && -n "$OH_PRIME_PROFILE" && "$OH_PRIME_PROFILE" != "null" ]]; then
    oh_prime_takeover "$base" "$conv_id" "$OH_PRIME_PROFILE" "$sig" || true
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
    if (( now - start_ts > total_timeout )); then echo "RALPH_BLOCKED: total timeout"; return 0; fi
    # §4.1: at idle timeout, classify the wedge — prose-without-tool-call gets a
    # specific "not agentic-capable" marker; a true no-output hang stays generic.
    if (( now - idle_at  > idle_timeout  )); then
      oh_idle_marker "$oh_actions_seen" "$oh_messages_seen"; return 0
    fi
    # Liveness heartbeat to stderr while waiting on a (possibly quiet) turn.
    if (( now - oh_hb_last >= oh_hb_every )); then
      printf '[oh-runner] waiting on agent turn (%ss idle, %ss elapsed)\n' \
        "$((now - idle_at))" "$((now - start_ts))" >&2
      oh_hb_last="$now"
    fi

    if ! oh_curl GET "$base/api/v1/conversation/$conv_id/events/search?sort_order=TIMESTAMP&limit=100&timestamp__gte=$last_iso" ""; then
      echo "RALPH_API_OFFLINE: events poll curl failed"; return 0
    fi
    if ! oh_check_status "events-poll"; then return 0; fi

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
        oh_error_marker "$(oh_extract_error_text "$events")" "$model"; return 0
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
        fi
      fi

      if marker="$(oh_detect_marker "$assistant_buf")"; then
        echo "$marker"; return 0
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
  [[ "$poll" =~ ^[0-9]+$ ]] || poll=2

  # In-iter spiral threshold (§4.1/§6). Default 3; clamp to a min of 2 so an
  # edit-twice-in-a-row never trips it. Absent on configs that predate Oracle
  # Prime — the // 3 default covers them with zero migration.
  OH_SPIRAL_THRESHOLD="$(jq -r '.oracle_prime.spiral_threshold // 3' "$CONFIG" 2>/dev/null)"
  [[ "$OH_SPIRAL_THRESHOLD" =~ ^[0-9]+$ ]] || OH_SPIRAL_THRESHOLD=3
  (( OH_SPIRAL_THRESHOLD < 2 )) && OH_SPIRAL_THRESHOLD=2
  oh_spiral_reset

  # Oracle Prime takeover/handback config (§4.2/§4.3/§6, T5). Capture the Worker
  # profile NAME NOW — `prof` is resolved to a full model string below, but
  # switch_profile takes a saved profile NAME, not a model id. The Prime profile
  # is resolved per §4.5 by the supervisor/init and persisted as profile_name.
  OH_WORKER_PROFILE="$prof"
  OH_PRIME_ENABLED="$(jq -r '.oracle_prime.enabled // false' "$CONFIG" 2>/dev/null)"
  [[ "$OH_PRIME_ENABLED" == "true" ]] || OH_PRIME_ENABLED="false"
  OH_PRIME_PROFILE="$(jq -r '.oracle_prime.profile_name // empty' "$CONFIG" 2>/dev/null)"
  OH_PRIME_MAX_ROUNDS="$(jq -r '.oracle_prime.prime_max_rounds // 12' "$CONFIG" 2>/dev/null)"
  [[ "$OH_PRIME_MAX_ROUNDS" =~ ^[0-9]+$ ]] || OH_PRIME_MAX_ROUNDS=12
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

  oh_poll_loop "$base" "$conv_id" "$poll" "$IDLE_TIMEOUT" "$TOTAL_TIMEOUT" "$prof"
  return 0
}

# Run unless sourced as a library for unit testing.
if [[ "${RALPH_OH_RUNNER_LIB:-0}" != "1" ]]; then
  oh_main "$@"
  exit $?
fi
