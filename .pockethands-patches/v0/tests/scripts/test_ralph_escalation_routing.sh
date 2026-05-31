#!/usr/bin/env bash
#
# test_ralph_escalation_routing.sh — Phase 5 escalation-routing tests
# ------------------------------------------------------------------------------
# Tests the below-threshold escalation routing in ralph_answer_question.sh
# (PRD §3.4 / §5.3, tracker "[Phase 5] Tests"). Covers the four scenarios the
# tracker line names:
#
#   1. routing test           — below-threshold + each mode → correct branch
#                               (chat / async / both→chat / both→async / bogus→both)
#   2. chat-resume test       — mode=chat, live emit SUCCEEDS → round emitted into
#                               the conversation, loop NOT paused (the human's
#                               answer via /answer-round resumes it), no async push
#   3. async-pause test       — mode=async → status flips to `awaiting_human`,
#                               a push is enqueued (POST /ralph/notify attempted),
#                               and the pending Q-*.md + round artifact stay on the
#                               dashboard (no answered/ file written)
#   4. presence-unknown→async — mode=both, presence probe fails/unknown → async
#                               (never drop the question)
#
# A programmable `curl` shim on PATH logs every call (METHOD URL) and returns a
# canned response per endpoint so NO real network is touched. The shim makes the
# oracle /predict pre-step return BELOW-threshold confidence so the driver always
# escalates (never auto-answers), then routes per `oracle_escalation_mode`.
#
# Plain `set -e` shell test: any failed assertion exits non-zero. Mirrors the
# tests/scripts/test_apply_knowledge_health_env.sh pattern (no pytest needed).
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tests/scripts/ -> repo root is four levels up:
#   .pockethands-patches/v0/tests/scripts/  ->  repo root
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
DRIVER="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_answer_question.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

command -v jq  >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }
[ -f "$DRIVER" ] || { echo "FAIL: driver under test not found: $DRIVER" >&2; exit 1; }

# ---- programmable curl shim --------------------------------------------------
SHIM="$(mktemp -d "${TMPDIR:-/tmp}/ralph-escal-shim.XXXXXX")"
cat > "$SHIM/curl" <<'SHIM_EOF'
#!/usr/bin/env bash
# Fake curl: log "METHOD URL" to $CURL_LOG and return a canned response/exit per
# endpoint. Behaviour controlled by env:
#   SHIM_PRESENCE = open | closed | fail   (GET /presence/heartbeat)
#   SHIM_EMIT     = ok | fail              (POST /conversation/{id}/question-round)
method=GET
url=
prev=
for a in "$@"; do
  [ "$prev" = "-X" ] && method="$a"
  case "$a" in http://*|https://*) url="$a" ;; esac
  prev="$a"
done
[ -n "${CURL_LOG:-}" ] && printf '%s %s\n' "$method" "$url" >> "$CURL_LOG"

case "$url" in
  *"/api/v1/oracle/predict"*)
    # Below threshold (0.85) + no prediction => the driver escalates.
    printf '{"confidence":0.10,"predicted":null,"nearest_refs":[]}'
    exit 0 ;;
  *"/api/v1/presence/heartbeat"*)
    case "${SHIM_PRESENCE:-fail}" in
      open)   printf '{"open":true}';  exit 0 ;;
      closed) printf '{"open":false}'; exit 0 ;;
      *)      exit 7 ;;   # network failure -> resp empty -> unknown -> async
    esac ;;
  *"/question-round"*)
    [ "${SHIM_EMIT:-ok}" = "ok" ] && exit 0 || exit 7 ;;
  *"/api/v1/ralph/notify"*) exit 0 ;;
  *"/api/v1/oracle/record"*) exit 0 ;;
  *) exit 0 ;;
esac
SHIM_EOF
chmod +x "$SHIM/curl"
trap 'rm -rf "$SHIM"' EXIT

# ---- fixture builder ---------------------------------------------------------
# Builds a throwaway project dir with .ralph/config.json (mode baked in),
# state.json (running), and one pending Q-*.md, then runs the driver under the
# shim. Echoes the project dir. Per-case shim behaviour via SHIM_PRESENCE/SHIM_EMIT.
QBASE="Q-20260531T000000Z-iter54-test"
run_case() {
  local mode="$1"
  local dir; dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-escal-case.XXXXXX")"
  mkdir -p "$dir/.ralph/questions/pending"
  cat > "$dir/.ralph/config.json" <<EOF
{ "state_path": ".ralph/state.json",
  "runner": { "kind": "openhands-conversation",
    "openhands": { "base_url": "https://example.invalid", "jwt": "tkn", "conversation_id": "conv-xyz" },
    "oracle": { "escalation_mode": "$mode", "learning_enabled": true,
                "autoanswer_confidence_threshold": 0.85 } } }
EOF
  cat > "$dir/.ralph/state.json" <<'EOF'
{ "version": 1, "status": "running", "blocked_on_question": null }
EOF
  local q="$dir/.ralph/questions/pending/$QBASE.md"
  cat > "$q" <<'EOF'
---
iter: 54
task: do a thing
asked_at: 2026-05-31T00:00:00Z
severity: blocking
---
# Question
Where should the widget store its draft state?

## Context
Looking at composer_draft_store.dart.

## Options I considered
1. Local only — shared_preferences; lost on reinstall.
2. Server-synced — survives reinstall; needs an endpoint.

## My default guess (if forced)
Local only — simplest and reversible.
EOF
  CURL_LOG="$dir/curl.log" : > "$dir/curl.log"
  # RALPH_OH_JWT empty => JWT falls back to config .runner.openhands.jwt ("tkn").
  PATH="$SHIM:$PATH" RALPH_OH_JWT="" CURL_LOG="$dir/curl.log" \
    SHIM_PRESENCE="${SHIM_PRESENCE:-fail}" SHIM_EMIT="${SHIM_EMIT:-ok}" \
    bash "$DRIVER" "$dir" "$q" >"$dir/out.log" 2>&1
  echo "$dir"
}

state_status()   { jq -r '.status'              "$1/.ralph/state.json" 2>/dev/null; }
state_blocked()  { jq -r '.blocked_on_question' "$1/.ralph/state.json" 2>/dev/null; }
answered_exists(){ [ -f "$1/.ralph/questions/answered/$QBASE.md" ]; }
pending_exists() { [ -f "$1/.ralph/questions/pending/$QBASE.md" ]; }
round_file()     { echo "$1/.ralph/questions/rounds/$QBASE.round.json"; }

# ============================================================================
echo "=== TEST 1: routing — async mode -> branch=async, awaiting_human ==="
D="$(SHIM_PRESENCE=fail SHIM_EMIT=ok run_case async)"
grep -q "mode=async branch=async" "$D/out.log" \
  && ok "async: audit records branch=async" || { bad "async: wrong branch"; cat "$D/out.log"; }
[ "$(state_status "$D")" = "awaiting_human" ] \
  && ok "async: status -> awaiting_human" || bad "async: status not awaiting_human (got $(state_status "$D"))"

echo "=== TEST 2: async-pause — status flips, push enqueued, dashboard keeps Q ==="
# (reuse D from the async case above)
[ "$(state_blocked "$D")" = "$QBASE.md" ] \
  && ok "async: blocked_on_question set for the dashboard" || bad "async: blocked_on_question not set"
grep -q "POST .*/api/v1/ralph/notify" "$D/curl.log" \
  && ok "async: push enqueued (POST /api/v1/ralph/notify attempted)" || { bad "async: no push attempted"; cat "$D/curl.log"; }
answered_exists "$D" \
  && bad "async: must NOT auto-answer (answered/ file present)" || ok "async: no answered/ file (waits for human)"
pending_exists "$D" \
  && ok "async: pending Q-*.md kept (dashboard surfaces it via /ralph/status)" || bad "async: pending file vanished"
[ -f "$(round_file "$D")" ] \
  && jq -e '.schema=="pockethands.question.v1" and .origin=="ralph_inloop"
            and .conversation_id=="conv-xyz" and .ralph_project_id=="conv-xyz"
            and .questions[0].allowOther==true' "$(round_file "$D")" >/dev/null \
  && ok "async: schema-valid ralph_inloop round artifact persisted for the card" \
  || { bad "async: round artifact missing/invalid"; cat "$(round_file "$D")" 2>/dev/null; }

echo "=== TEST 3: chat-resume — mode=chat, emit OK -> round emitted, NOT paused ==="
D="$(SHIM_PRESENCE=fail SHIM_EMIT=ok run_case chat)"
grep -q "mode=chat branch=chat" "$D/out.log" \
  && ok "chat: audit records branch=chat" || { bad "chat: wrong branch"; cat "$D/out.log"; }
grep -q "POST .*/api/v1/conversation/conv-xyz/question-round" "$D/curl.log" \
  && ok "chat: round emitted into the live conversation" || { bad "chat: no question-round POST"; cat "$D/curl.log"; }
grep -q "answering resumes the loop" "$D/out.log" \
  && ok "chat: logs that answering resumes the loop" || bad "chat: missing resume log"
[ "$(state_status "$D")" = "running" ] \
  && ok "chat: loop NOT paused (status stays running; answer resumes it)" || bad "chat: status changed to $(state_status "$D") (should stay running)"
grep -q "POST .*/api/v1/ralph/notify" "$D/curl.log" \
  && bad "chat: should NOT fire an async push on a successful emit" || ok "chat: no async push (chat path, not async)"
answered_exists "$D" \
  && bad "chat: must NOT auto-answer" || ok "chat: no answered/ file (human answers in chat)"

echo "=== TEST 4: presence-unknown -> async (mode=both, probe fails) ==="
D="$(SHIM_PRESENCE=fail SHIM_EMIT=ok run_case both)"
grep -q "mode=both branch=async presence=unknown" "$D/out.log" \
  && ok "both: presence unknown -> async (never drop)" || { bad "both: did not fall back to async"; cat "$D/out.log"; }
[ "$(state_status "$D")" = "awaiting_human" ] \
  && ok "both->async: status -> awaiting_human" || bad "both->async: status not awaiting_human"
grep -q "POST .*/api/v1/ralph/notify" "$D/curl.log" \
  && ok "both->async: push enqueued" || bad "both->async: no push attempted"

echo "=== TEST 5: routing — mode=both, presence OPEN -> chat ==="
D="$(SHIM_PRESENCE=open SHIM_EMIT=ok run_case both)"
grep -q "mode=both branch=chat presence=open" "$D/out.log" \
  && ok "both: presence open -> chat" || { bad "both: did not route to chat when present"; cat "$D/out.log"; }
[ "$(state_status "$D")" = "running" ] \
  && ok "both->chat: loop NOT paused" || bad "both->chat: status changed (should stay running)"
grep -q "POST .*/question-round" "$D/curl.log" \
  && ok "both->chat: round emitted" || bad "both->chat: no emit"

echo "=== TEST 6: chat emit FAILS -> async fallback (never drop the Q) ==="
D="$(SHIM_PRESENCE=fail SHIM_EMIT=fail run_case chat)"
grep -q "falling back to async" "$D/out.log" \
  && ok "chat emit fail -> async fallback" || { bad "chat: no async fallback on emit fail"; cat "$D/out.log"; }
[ "$(state_status "$D")" = "awaiting_human" ] \
  && ok "chat-fallback: status -> awaiting_human" || bad "chat-fallback: status not paused"
pending_exists "$D" && ok "chat-fallback: pending Q-*.md kept" || bad "chat-fallback: pending lost"

echo "=== TEST 7: bogus mode normalises to both ==="
D="$(SHIM_PRESENCE=fail SHIM_EMIT=ok run_case wibble)"
grep -q "mode=both" "$D/out.log" \
  && ok "bogus mode -> both" || { bad "bogus mode not normalised"; cat "$D/out.log"; }

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
