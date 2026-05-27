#!/usr/bin/env bash
# test_oh_path_no_claude_deps.sh — acceptance test for tracker box:
#   "No `claude` binary, no tmux, and no Anthropic credentials are needed to
#    run a `openhands-conversation` loop end-to-end."
# (PRD POCKETHANDS_RALPH_MULTI_MODEL_RUNNER §12 / G6 / §9.1-§9.3)
# ------------------------------------------------------------------------------
# This test proves the openhands-conversation runner PATH — the runner script
# plus its three driver dispatch sites (_loop_inner.sh §9.2, ralph_run.sh §9.3,
# ralph_answer_question.sh §9.1) — needs neither the `claude` CLI, nor tmux, nor
# any Anthropic credential, both STATICALLY and DYNAMICALLY:
#
#   STATIC  (S1-S6): the runner code + each openhands-conversation dispatch arm
#           (comments stripped) routes to ralph_runner_openhands.sh and contains
#           no `claude`/`tmux`/`anthropic` token and no delegation to the
#           python/claude runners.
#   DYNAMIC (D1-D2): with fake-failing `claude` and `tmux` shims placed FIRST on
#           PATH and the common Anthropic credential env vars unset, the runner
#           (1) terminates with a RALPH_* marker on a JWT-missing config, and
#           (2) runs a FULL iter end-to-end against a fake OH server to
#           RALPH_ITER_OK — and in BOTH cases neither shim is ever invoked.
#
# Run: bash tests/scripts/test_oh_path_no_claude_deps.sh
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SCRIPTS="$REPO_ROOT/.cursor/skills/ralph/scripts"
RUNNER="$SCRIPTS/ralph_runner_openhands.sh"
DRIVER="$SCRIPTS/_loop_inner.sh"
RUN="$SCRIPTS/ralph_run.sh"
ORACLE="$SCRIPTS/ralph_answer_question.sh"
FAKE_SERVER="$SCRIPT_DIR/fake_oh_server.py"

PASS=0
FAIL=0
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL+1)); }
ok()   { echo "PASS: $*";        PASS=$((PASS+1)); }

for f in "$RUNNER" "$DRIVER" "$RUN" "$ORACLE" "$FAKE_SERVER"; do
  [ -f "$f" ] || { echo "FATAL: missing file: $f" >&2; exit 2; }
done
command -v jq      >/dev/null || { echo "FATAL: jq required"      >&2; exit 2; }
command -v curl    >/dev/null || { echo "FATAL: curl required"    >&2; exit 2; }
command -v python3 >/dev/null || { echo "FATAL: python3 required" >&2; exit 2; }

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/oh-no-claude.XXXXXX")"
SERVER_PID=""
cleanup() { [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$TMP_ROOT"; }
trap cleanup EXIT

echo "=== openhands-conversation path needs no claude/tmux/anthropic ==="

# --- helpers ------------------------------------------------------------------

# strip_comments <file>: drop whole-line shell comments so our token scans see
# CODE only (the scripts deliberately MENTION claude/tmux/anthropic in comments
# to explain that they are NOT used — those mentions must not trip the scan).
strip_comments() { grep -vE '^[[:space:]]*#' "$1"; }

# arm <file> <start_ere> <end_ere>: print the comment-stripped region from the
# first line matching <start_ere> (inclusive) through the first SUBSEQUENT line
# matching <end_ere> (inclusive). Empty output ⇒ the arm wasn't found.
arm() {
  strip_comments "$1" | awk -v s="$2" -v e="$3" '
    !f && $0 ~ s { f=1; print; next }
    f           { print; if ($0 ~ e) exit }
  '
}

# assert_clean <label> <text>: the region must be non-empty and contain no
# claude/tmux/anthropic token (case-insensitive) and no delegation to the
# python/claude runners.
assert_clean() {
  local label="$1" text="$2" hit
  if [[ -z "$text" ]]; then fail "$label: arm not found (extraction empty)"; return; fi
  hit="$(printf '%s\n' "$text" | grep -niE 'claude|tmux|anthropic|ralph_runner\.py|ralph_runner_claude|RUNNER_CLAUDE|RUNNER_PY|python3' || true)"
  if [[ -n "$hit" ]]; then
    fail "$label: forbidden token(s) in openhands code path -> ${hit//$'\n'/ ; }"
  else
    ok "$label: openhands code path has no claude/tmux/anthropic dependency"
  fi
}

# --- STATIC -------------------------------------------------------------------

# S1: runner present + executable.
if [[ -x "$RUNNER" ]]; then ok "S1 ralph_runner_openhands.sh exists and is executable"
else fail "S1 ralph_runner_openhands.sh missing or not executable"; fi

# S2/S3: the whole runner (comments stripped) is free of claude/tmux/anthropic
# and never delegates to the python/claude runners.
assert_clean "S2/S3 runner" "$(strip_comments "$RUNNER")"

# S4: _loop_inner.sh openhands-conversation case arm routes to the OH runner and
#     is claude/tmux/anthropic-free.
arm_loop="$(arm "$DRIVER" 'openhands-conversation\)' ';;')"
if printf '%s\n' "$arm_loop" | grep -q 'RUNNER_OH\|ralph_runner_openhands'; then
  ok "S4 _loop_inner.sh openhands arm dispatches to ralph_runner_openhands.sh"
else
  fail "S4 _loop_inner.sh openhands arm does not route to the OH runner"
fi
assert_clean "S4 _loop_inner.sh arm" "$arm_loop"

# S5: ralph_run.sh openhands-conversation preflight arm checks curl+jq (not
#     claude/tmux) and is claude/tmux/anthropic-free.
arm_run="$(arm "$RUN" '== "openhands-conversation"' '^else$')"
if printf '%s\n' "$arm_run" | grep -q 'command -v curl' \
   && printf '%s\n' "$arm_run" | grep -q 'command -v jq'; then
  ok "S5 ralph_run.sh openhands preflight requires curl+jq"
else
  fail "S5 ralph_run.sh openhands preflight missing curl/jq checks"
fi
assert_clean "S5 ralph_run.sh arm" "$arm_run"

# S6: ralph_answer_question.sh — the openhands validation arm checks curl+jq
#     (not claude/tmux), and the dispatch routes the oracle to the OH runner.
arm_ans="$(arm "$ORACLE" '== "openhands-conversation"' '^else$')"
if printf '%s\n' "$arm_ans" | grep -q 'command -v curl' \
   && printf '%s\n' "$arm_ans" | grep -q 'command -v jq'; then
  ok "S6a ralph_answer_question.sh openhands validation requires curl+jq"
else
  fail "S6a ralph_answer_question.sh openhands validation missing curl/jq checks"
fi
assert_clean "S6a ralph_answer_question.sh validation arm" "$arm_ans"
if strip_comments "$ORACLE" | grep -q 'bash "\$RUNNER_OH"'; then
  ok "S6b ralph_answer_question.sh oracle dispatch invokes the OH runner"
else
  fail "S6b ralph_answer_question.sh oracle dispatch does not invoke \$RUNNER_OH"
fi

# --- DYNAMIC ------------------------------------------------------------------
# Place fake-failing claude/tmux shims FIRST on PATH. If ANY code in the runner
# path execs claude or tmux, the shim fires, records a sentinel, and exits 1.
FAKE_BIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKE_BIN"
for b in claude tmux; do
  cat > "$FAKE_BIN/$b" <<EOF
#!/usr/bin/env bash
# shim: records that the forbidden binary '$b' was invoked, then fails.
touch "$TMP_ROOT/${b}_invoked"
echo "FORBIDDEN: $b was invoked by the openhands path" >&2
exit 1
EOF
  chmod +x "$FAKE_BIN/$b"
done

# shims_clean <label>: assert neither shim fired.
shims_clean() {
  local label="$1"
  if [[ -e "$TMP_ROOT/claude_invoked" || -e "$TMP_ROOT/tmux_invoked" ]]; then
    fail "$label: a claude/tmux shim WAS invoked"
    rm -f "$TMP_ROOT/claude_invoked" "$TMP_ROOT/tmux_invoked"
  else
    ok "$label: neither claude nor tmux was invoked"
  fi
}

mk_cfg() {  # mk_cfg <workspace> <base_url> [conversation_id_json]
  local ws="$1" base="$2" conv="${3:-null}"
  mkdir -p "$ws/.ralph"
  cat > "$ws/.ralph/config.json" <<EOF
{
  "runner": {
    "kind": "openhands-conversation",
    "openhands": {
      "base_url": "$base",
      "jwt_env": "RALPH_OH_JWT",
      "profile_name": "default",
      "selected_repository": null,
      "selected_branch": null,
      "conversation_id": $conv,
      "system_message_suffix": null,
      "poll_interval_sec": 1
    }
  }
}
EOF
  echo '{"current_iter":1,"runner_conversation_id":null}' > "$ws/.ralph/state.json"
  echo "Implement the first unchecked tracker task." > "$ws/.ralph/prompt.md"
}

# D1: JWT-missing iter terminates with a RALPH_* marker; no claude/tmux invoked.
WS1="$TMP_ROOT/ws1"; mk_cfg "$WS1" "http://127.0.0.1:9"
out1="$(PATH="$FAKE_BIN:$PATH" RALPH_OH_JWT="" \
        env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
          bash "$RUNNER" --prompt-file "$WS1/.ralph/prompt.md" --workspace "$WS1" \
            --idle-timeout-sec 5 --total-timeout-sec 5 2>/dev/null)"
last1="$(printf '%s' "$out1" | awk 'NF{l=$0} END{print l}')"
if [[ "$last1" =~ ^RALPH_ ]]; then
  ok "D1 runner emits a RALPH_* marker with no JWT (got: $last1)"
else
  fail "D1 no RALPH_* marker (last line: '$last1')"
fi
shims_clean "D1"

# D2: full end-to-end iter against a fake OH server reaches RALPH_ITER_OK with
#     claude+tmux shadowed and Anthropic creds unset; no shim is invoked.
PORT_FILE="$TMP_ROOT/port"
python3 "$FAKE_SERVER" --port-file "$PORT_FILE" --log-file "$TMP_ROOT/req.log" --marker RALPH_ITER_OK &
SERVER_PID=$!
disown "$SERVER_PID" 2>/dev/null || true
PORT=""
for _ in $(seq 1 50); do [[ -s "$PORT_FILE" ]] && { PORT="$(cat "$PORT_FILE")"; break; }; sleep 0.1; done
if [[ -z "$PORT" ]]; then
  fail "D2 fake OH server never reported a port"
else
  WS2="$TMP_ROOT/ws2"; mk_cfg "$WS2" "http://127.0.0.1:$PORT"
  out2="$(PATH="$FAKE_BIN:$PATH" RALPH_OH_JWT="dyn-jwt-xyz" \
          env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
            bash "$RUNNER" --prompt-file "$WS2/.ralph/prompt.md" --workspace "$WS2" \
              --idle-timeout-sec 10 --total-timeout-sec 20 --verbose 2>/dev/null)"
  if printf '%s\n' "$out2" | grep -q '^RALPH_ITER_OK$'; then
    ok "D2 full iter reaches RALPH_ITER_OK with claude/tmux shadowed + no Anthropic creds"
  else
    fail "D2 did not reach RALPH_ITER_OK (out: $(printf '%s' "$out2" | tr '\n' '|'))"
  fi
  shims_clean "D2"
fi

echo "----------------------------------------------------------"
echo "Passed: $PASS   Failed: $FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL GREEN: openhands-conversation path needs no claude/tmux/anthropic"
