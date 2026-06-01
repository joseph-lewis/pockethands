#!/usr/bin/env bash
# ralph_answer_question.sh — invoke the oracle to answer a pending Ralph question.
#
# Usage: ralph_answer_question.sh <project_dir> <question_file>
#
# This is the "oracle" arm of the Ralph loop. When an iteration raises a
# question (writes .ralph/questions/pending/Q-*.md and exits RALPH_QUESTION),
# the supervisor calls THIS script to answer it. The answer is written to
# .ralph/questions/answered/<same-name>.md and the loop resumes.
#
# Two runner arms:
#   - claude-tmux: spawn a fresh `claude` in tmux, feed it the oracle prompt.
#   - openhands-conversation: POST the oracle prompt as a user turn into a
#     dedicated per-user OpenHands conversation over curl+jq+JWT
#     (delegated to ralph_oracle.sh).
#
# The oracle NEVER writes code. It only answers the question.
#
# ── Phase 4 augmentation (PRD §5.2 / §5.3) ──────────────────────────────────
# BEFORE invoking the LLM oracle arm, this driver consults the per-user oracle
# confidence engine via POST /api/v1/oracle/predict (with RALPH_OH_JWT). If the
# returned confidence is >= oracle_autoanswer_confidence_threshold (default
# 0.85), the predicted choice is auto-written to answered/ and the decision is
# recorded via POST /api/v1/oracle/record (answered_by=oracle_predicted) — no
# LLM turn is spent.
#
# ── Phase 5 escalation routing (PRD §3.4 / §5.3) ────────────────────────────
# When confidence is BELOW threshold, the question is NOT auto-answered — it is
# escalated to the HUMAN, routed by the per-user `oracle_escalation_mode`:
#   • chat  — emit a `pockethands.question.v1` round (origin ralph_inloop,
#             ralph_project_id set) into the conversation event stream so the
#             Phase-2 widget renders a live card; the human answers via
#             POST /conversation/{id}/answer-round (or the dashboard), which
#             writes answered/ + moves pending/ -> resolved/ and resumes the loop.
#   • async — pause the loop (status `awaiting_human`), fire a push (Phase 7),
#             and surface the pending question on the Ralph dashboard.
#   • both  — chat if the app/conversation is present (presence probe), else
#             async. (default)
# A question is NEVER dropped: unknown presence or an unavailable live-emit
# surface falls back to async so the pending file always reaches the dashboard.
# EVERY high-confidence auto-resolution calls /oracle/record so the engine keeps
# learning the user's style; the human's escalated answer is recorded by the
# answer endpoint's caller. All network calls are best-effort: if the oracle API
# is unreachable or learning is disabled, the driver degrades gracefully and
# never blocks the loop.

set -euo pipefail

PROJECT_DIR="${1:?usage: ralph_answer_question.sh <project_dir> <question_file>}"
QUESTION_FILE="${2:?usage: ralph_answer_question.sh <project_dir> <question_file>}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_DIR="$PROJECT_DIR/.ralph"
CONFIG_JSON="$RALPH_DIR/config.json"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log() { printf '[oracle] %s\n' "$*" >&2; }

jqr() { jq -r "$1" "$CONFIG_JSON" 2>/dev/null || true; }

# Float >= compare without bc (awk is universal). Returns 0 (true) if a >= b.
fge() { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { exit !((a+0) >= (b+0)) }'; }

# ---------------------------------------------------------------------------
# Resolve runner kind
# ---------------------------------------------------------------------------
RUNNER_KIND="$(jqr '.runner.kind')"
[ -z "$RUNNER_KIND" ] && RUNNER_KIND="claude-tmux"

log "runner kind: $RUNNER_KIND"

# ---------------------------------------------------------------------------
# Resolve oracle API config (Phase 4)
#   base_url + JWT reuse the openhands runner block; the threshold + learning
#   flag honour env overrides first, then config, then the PRD §0.1 defaults.
# ---------------------------------------------------------------------------
BASE_URL="$(jqr '.runner.openhands.base_url')"
JWT="${RALPH_OH_JWT:-}"
[ -z "$JWT" ] && JWT="$(jqr '.runner.openhands.jwt')"

THRESHOLD="${RALPH_ORACLE_AUTOANSWER_THRESHOLD:-}"
[ -z "$THRESHOLD" ] && THRESHOLD="$(jqr '.runner.oracle.autoanswer_confidence_threshold')"
[ -z "$THRESHOLD" ] && THRESHOLD="0.85"

LEARNING_ENABLED="${RALPH_ORACLE_LEARNING_ENABLED:-}"
[ -z "$LEARNING_ENABLED" ] && LEARNING_ENABLED="$(jqr '.runner.oracle.learning_enabled')"
[ -z "$LEARNING_ENABLED" ] && LEARNING_ENABLED="true"

# Phase 5 (§3.4): where a BELOW-threshold question is routed to the human.
#   chat | async | both (default). Env override → config → default. Anything
#   unrecognised normalises to `both` (the safe default that never drops a Q).
ESCALATION_MODE="${RALPH_ORACLE_ESCALATION_MODE:-}"
[ -z "$ESCALATION_MODE" ] && ESCALATION_MODE="$(jqr '.runner.oracle.escalation_mode')"
[ -z "$ESCALATION_MODE" ] && ESCALATION_MODE="both"
case "$ESCALATION_MODE" in chat|async|both) ;; *) ESCALATION_MODE="both" ;; esac

# The ralph project_id IS the originating conversation_id (server ralph.py §5).
CONV_ID="$(jqr '.runner.openhands.conversation_id')"
PROJECT_ID="$CONV_ID"
STATE_PATH="$RALPH_DIR/state.json"

# ---------------------------------------------------------------------------
# Build the oracle prompt from the question file + the full loop context.
# Per PRD §4.4 / tracker T5 the oracle (a strong model overseeing a weaker
# worker) must see SIX context sections so it can give real guidance:
#   1. the PRD              4. the last ~30 journal entries (what was tried)
#   2. the question         5. the guardrails (hard-won lessons)
#   3. the tracker          6. <USER_PAST_DECISIONS> (per-user recall, §5.3)
# This mirrors the "What you must read, in order" list in prompts/oracle.md.
# ---------------------------------------------------------------------------
ORACLE_PROMPT_TEMPLATE="$SCRIPT_DIR/../prompts/oracle.md"

QUESTION_BODY="$(cat "$QUESTION_FILE")"

PRD_PATH="$RALPH_DIR/prd.md"
PRD_BODY=""
[ -f "$PRD_PATH" ] && PRD_BODY="$(cat "$PRD_PATH")"

TRACKER_PATH="$RALPH_DIR/tracker.md"
TRACKER_BODY=""
[ -f "$TRACKER_PATH" ] && TRACKER_BODY="$(cat "$TRACKER_PATH")"

GUARDRAILS_PATH="$RALPH_DIR/guardrails.md"
GUARDRAILS_BODY=""
[ -f "$GUARDRAILS_PATH" ] && GUARDRAILS_BODY="$(cat "$GUARDRAILS_PATH")"

# Last ~30 journal entries. Entries are delimited by `### iter-<N>` headers (the
# literal `### iter-NNN` example inside the format code-fence has no digits, so
# `^### iter-[0-9]` never matches it). Falls back to the whole file when there
# are <=30 entries. Buffers the file in awk — journals are tiny.
JOURNAL_PATH="$RALPH_DIR/journal.md"
JOURNAL_BODY=""
if [ -f "$JOURNAL_PATH" ]; then
  JOURNAL_BODY="$(awk '
    /^### iter-[0-9]/ { n++; start[n]=NR }
    { line[NR]=$0 }
    END {
      if (NR == 0) exit
      first = (n > 30) ? start[n-29] : 1
      for (i=first; i<=NR; i++) print line[i]
    }
  ' "$JOURNAL_PATH" 2>/dev/null || cat "$JOURNAL_PATH")"
fi

# ---------------------------------------------------------------------------
# Compose the full prompt (used by the LLM oracle arms)
# ---------------------------------------------------------------------------
FULL_PROMPT="$(mktemp -t ralph-oracle-prompt.XXXXXX)"
trap 'rm -f "$FULL_PROMPT"' EXIT

# §5.3: the predict pre-step fills this with the engine's nearest_refs JSON array
# (the <USER_PAST_DECISIONS> recall block). Empty here at compose time / cold
# start — emit_past_decisions_block then prints the tag with a cold-start note so
# the marker-contract section is ALWAYS present in the composed prompt.
ORACLE_NEAREST_REFS=""

# Render the <USER_PAST_DECISIONS> block from ORACLE_NEAREST_REFS (a nearest_refs
# JSON array). Always emits the open/close tags; lists the refs when present,
# else a cold-start note. Same ref schema as inject_past_decisions() below
# (which appends post-predict on the legacy LLM arm); this one is the compose-
# time block so the section is present unconditionally.
emit_past_decisions_block() {
  local refs="$ORACLE_NEAREST_REFS" n=0
  [ -n "$refs" ] && n="$(printf '%s' "$refs" | jq 'length' 2>/dev/null || echo 0)"
  printf '\n\n---\n\n'
  printf '<USER_PAST_DECISIONS>\n'
  if [ "${n:-0}" -gt 0 ] 2>/dev/null; then
    printf 'The per-user oracle confidence engine returned these %s nearest past decisions for THIS user (most similar first). Mirror the consistent choice; see prompts/oracle.md.\n\n' "$n"
    printf '%s' "$refs" | jq -r '
      to_entries[]
      | "\(.key + 1). [similarity \(.value.similarity // 0)] (category: \(.value.category // "?")) "
        + "\"\(.value.question_text // "" | gsub("\n"; " "))\" -> chose: \(.value.chosen // "(none)")"
        + "  (project \(.value.project_id // "?"), \(.value.ts // "?"))"
    ' 2>/dev/null || true
  else
    printf '(none yet — cold start, or the per-user oracle engine was unreachable. No prior decisions recorded for this user.)\n'
  fi
  printf '</USER_PAST_DECISIONS>\n'
}

# T14 (PRD): the "Detecting stall patterns" section, mirrored verbatim from the
# Homer oracle prompt (~/.cursor/skills/homer/prompts/oracle.md) with the only
# adaptation being the project-local guardrails path (.homer -> .ralph). It is
# spliced into the composed oracle prompt BEFORE the "## Decision principles"
# section so these diagnostics take PRIORITY over the general decision
# principles when the worker is stuck on a timeout / retry-loop / analysis-
# paralysis stall.
stall_patterns_section() {
  cat <<'STALL_EOF'
## Detecting stall patterns — diagnose before deciding

If the question body or the agent.log excerpt it references shows ANY of these, apply these
rules FIRST (higher priority than the general decision principles):

1. **"timed out after N s" on a build/install command** — the command is probably fine; it just
   needs a longer `timeout_sec`. Answer: *"Retry with `timeout_sec: N*2`. The command is NOT
   broken — the default timeout is insufficient for this build step."* Include the exact corrected
   `run_shell` call with the explicit `timeout_sec`. Common targets: flutter/gradle → 900,
   cargo → 1200, docker build → 1800.

2. **Same shell command repeated 3+ times with the same failure** — the loop is stuck in a
   retry loop. Answer MUST: (a) identify the root cause from the error output, (b) give a
   DIFFERENT approach that avoids the loop, (c) explicitly say "Do NOT run `<failing command>`
   again without changing the approach first." Optionally append a guardrail lesson to
   `.ralph/guardrails.md` so future iters don't repeat the mistake.

3. **"assembleDebug" / Gradle / `flutter run` mentioned with timeout** — almost always a
   timeout, not a build failure. Tell the loop: use `timeout_sec: 900` minimum; silence during
   Gradle compile (up to 5 min) is NORMAL and NOT a hang.

4. **"ERROR: command timed out" + build-in-progress phrases ("Running Gradle task",
   "assembleDebug", "compiling", "linking") in the same error** — the build was mid-compile when
   killed. Answer: *"Build was working. Retry with `timeout_sec: 900`. Do not change the
   command or approach."*

5. **Worker appears to be doing only file-reading or orientation for many rounds without any
   concrete build/test/deploy action** — scope creep or analysis paralysis. Answer: pick ONE
   concrete next action and say *"Stop reading files. Your next run_shell call must be: `<exact
   command>`. Do it now."* Be directive.

### Writing a guardrail lesson back into the running session (optional)

When you diagnose a SYSTEMATIC mistake — a stall pattern the loop keeps hitting, a wrong
approach repeated across multiple iters, a class of error that future iterations will repeat
unless warned — you MAY persist a lesson so the live `.ralph/guardrails.md` immune system
learns it immediately. To do so, emit — anywhere in your answer — the sentinel line
`RALPH_ORACLE_GUARDRAIL_LESSON:` on a line by itself, immediately followed by a lesson block
in this EXACT format:

    RALPH_ORACLE_GUARDRAIL_LESSON:
    ## Lesson <ISO-date> (oracle)
    - <what the loop kept doing wrong — 1-2 lines>
    - <the rule future iters must follow instead — 1-2 lines>

Keep the body to 5–10 lines max. The driver parses this sentinel after you exit and atomically
appends the lesson block to `.ralph/guardrails.md`, so the very next iteration sees it. Emit it
ONLY for a REAL systematic mistake — never for a one-off ambiguity or a normal decision. If you
have no systematic lesson, do NOT emit the sentinel.
STALL_EOF
}

# Emit the oracle.md template, splicing the stall-patterns section in right
# before the "## Decision principles" header (T14) so it takes priority. If that
# header is ever absent from the template, the template is emitted unchanged
# followed by the section (so the section is never dropped).
emit_oracle_template_with_stall_patterns() {
  local ln
  ln="$(grep -n '^## Decision principles' "$ORACLE_PROMPT_TEMPLATE" 2>/dev/null | head -1 | cut -d: -f1)"
  if [ -n "$ln" ] && [ "$ln" -gt 1 ] 2>/dev/null; then
    head -n "$((ln - 1))" "$ORACLE_PROMPT_TEMPLATE"
    stall_patterns_section
    printf '\n'
    tail -n "+$ln" "$ORACLE_PROMPT_TEMPLATE"
  else
    cat "$ORACLE_PROMPT_TEMPLATE"
    printf '\n'
    stall_patterns_section
  fi
}

# Emit the full composed oracle prompt to stdout (the six context sections).
compose_oracle_prompt() {
  emit_oracle_template_with_stall_patterns
  printf '\n\n---\n\n'
  printf '## The PRD (for context)\n\n'
  printf '%s\n' "$PRD_BODY"
  printf '\n\n---\n\n'
  printf '## The tracker (what is done / what is blocked)\n\n'
  printf '%s\n' "$TRACKER_BODY"
  printf '\n\n---\n\n'
  printf '## Recent journal entries (last ~30 — what the worker tried + failure modes)\n\n'
  printf '%s\n' "$JOURNAL_BODY"
  printf '\n\n---\n\n'
  printf '## Guardrails (hard-won lessons)\n\n'
  printf '%s\n' "$GUARDRAILS_BODY"
  printf '\n\n---\n\n'
  printf '## The question to answer\n\n'
  printf '%s\n' "$QUESTION_BODY"
  emit_past_decisions_block
}

compose_oracle_prompt > "$FULL_PROMPT"

# Test seam: RALPH_ANSWER_COMPOSE_ONLY=1 dumps the composed prompt and exits, so
# the T5 fixture test can assert all six context sections are present without any
# network / oracle-engine call. No effect on the normal resolution path.
if [ "${RALPH_ANSWER_COMPOSE_ONLY:-0}" = "1" ]; then
  cat "$FULL_PROMPT"
  exit 0
fi

# ---------------------------------------------------------------------------
# Answer sink
# ---------------------------------------------------------------------------
ANSWER_FILE="$RALPH_DIR/questions/answered/$(basename "$QUESTION_FILE")"

emit_answer() {
  # $1 = answer body (markdown)
  mkdir -p "$(dirname "$ANSWER_FILE")"
  printf '%s\n' "$1" > "$ANSWER_FILE"
  log "answer written to $ANSWER_FILE"
}

# ---------------------------------------------------------------------------
# T15 — oracle-written guardrail lessons
#
# When the oracle diagnoses a SYSTEMATIC mistake it MAY emit (per the T14 prompt
# instruction) the sentinel `RALPH_ORACLE_GUARDRAIL_LESSON:` on its own line,
# followed by a lesson block (`## Lesson <ISO-date> (oracle)\n<5-10 lines>`).
# After the oracle exits, the driver parses that sentinel out of the oracle's
# raw stdout and atomically appends the lesson block to .ralph/guardrails.md so
# the very NEXT iteration sees it. The lesson presence is also surfaced to the
# human via the `oracle_lesson_appended` frontmatter field on the answer file.
# ---------------------------------------------------------------------------

# Parse the RALPH_ORACLE_GUARDRAIL_LESSON sentinel out of a file holding the
# oracle's raw stdout and append the lesson block to $GUARDRAILS_PATH.
#   $1 = path to the oracle-stdout file.
# Echoes "1" if a lesson was appended, "0" otherwise. Never aborts the script.
# The block is bounded (leading blanks skipped; ends at the first blank line
# after content, or 12 lines, whichever comes first) so trailing answer prose
# never leaks into guardrails.md.
parse_and_append_guardrail_lesson() {
  local src="${1:-}"
  [ -n "$src" ] && [ -f "$src" ] || { printf '0'; return 0; }

  local block
  block="$(awk '
    BEGIN { grab=0; n=0 }
    !grab && /^[[:space:]]*RALPH_ORACLE_GUARDRAIL_LESSON:/ {
      grab=1
      rest=$0
      sub(/^[[:space:]]*RALPH_ORACLE_GUARDRAIL_LESSON:[[:space:]]*/, "", rest)
      if (length(rest) > 0) { print rest; n++ }
      next
    }
    grab {
      if ($0 ~ /^[[:space:]]*$/) { if (n > 0) exit; else next }
      print; n++
      if (n >= 12) exit
    }
  ' "$src" 2>/dev/null || true)"

  [ -n "$block" ] || { printf '0'; return 0; }

  # Atomic-ish append: a single redirected write of the (separator + block).
  {
    printf '\n'
    printf '%s\n' "$block"
  } >> "$GUARDRAILS_PATH"
  log "appended oracle guardrail lesson to $GUARDRAILS_PATH"
  printf '1'
  return 0
}

# Write the oracle answer file from the oracle's raw stdout, prepending the
# `oracle_lesson_appended` frontmatter field (T15) for the human's morning
# review. $1 = oracle-stdout file; $2 = "1" if a lesson was appended else "0".
write_oracle_answer_with_lesson_flag() {
  local src="${1:-}" appended="${2:-0}" flag="false"
  [ "$appended" = "1" ] && flag="true"
  mkdir -p "$(dirname "$ANSWER_FILE")"
  {
    printf -- '---\n'
    printf 'oracle_lesson_appended: %s\n' "$flag"
    printf -- '---\n'
    [ -n "$src" ] && [ -f "$src" ] && cat "$src"
  } > "$ANSWER_FILE"
  log "answer written to $ANSWER_FILE (oracle_lesson_appended=$flag)"
}

# Test seam (T15): RALPH_ANSWER_LESSON_FROM=<file> drives the guardrail-lesson
# parse + answer-frontmatter path against a mock oracle-stdout file — no network,
# no oracle-engine call — so the unit test can assert that a sentinel-bearing
# stdout appends the lesson to guardrails.md (and a sentinel-free stdout does
# NOT). This IS the real parse code path; the production oracle arms invoke the
# same two functions on the oracle's captured stdout after it exits.
if [ -n "${RALPH_ANSWER_LESSON_FROM:-}" ]; then
  _lesson_appended="$(parse_and_append_guardrail_lesson "$RALPH_ANSWER_LESSON_FROM")"
  write_oracle_answer_with_lesson_flag "$RALPH_ANSWER_LESSON_FROM" "$_lesson_appended"
  log "lesson-test seam: appended=$_lesson_appended"
  exit 0
fi

# ---------------------------------------------------------------------------
# Phase 4 — per-user oracle confidence engine (predict + record)
# ---------------------------------------------------------------------------

# Build the FLAT /predict request body (the endpoint binds the JSON directly to
# OraclePredictRequest — NOT a {question:...} wrapper). We pass the whole Ralph
# Q-*.md as `question_text`; the engine extracts the §5.1 features from it. We
# deliberately do NOT send `user_id` (the server derives it from the JWT sub and
# rejects a body user_id) — isolation is enforced server-side (PRD §5).
predict_body() {
  jq -n --arg text "$QUESTION_BODY" '{question_text: $text}'
}

oracle_api_ready() {
  [ -n "$BASE_URL" ] && [ -n "$JWT" ]
}

# Echo the raw predict response JSON ({predicted,confidence,nearest_refs}) or
# nothing on any failure. Never aborts the script.
oracle_api_predict() {
  oracle_api_ready || return 1
  curl -sS --max-time 30 -X POST \
    "$BASE_URL/api/v1/oracle/predict" \
    -H "Authorization: Bearer $JWT" \
    -H 'Content-Type: application/json' \
    -d "$(predict_body)" 2>/dev/null || true
}

# $1 = a FLAT /record request body (OracleRecordRequest shape, with a top-level
# `answered_by` of exactly "oracle" or "human"). Best-effort; failures are
# logged, never fatal.
oracle_api_record() {
  [ "$LEARNING_ENABLED" = "true" ] || { log "oracle learning disabled — skip record"; return 0; }
  oracle_api_ready || { log "oracle API not configured — skip record"; return 0; }
  curl -sS --max-time 30 -X POST \
    "$BASE_URL/api/v1/oracle/record" \
    -H "Authorization: Bearer $JWT" \
    -H 'Content-Type: application/json' \
    -d "$1" 2>/dev/null >/dev/null || log "oracle record failed (non-fatal)"
}

# PRE-STEP: returns 0 if it auto-answered (loop can resume), 1 to escalate.
oracle_prestep() {
  if [ "$LEARNING_ENABLED" != "true" ]; then
    log "oracle learning disabled — skipping predict pre-step"
    return 1
  fi
  if ! oracle_api_ready; then
    log "oracle API not configured (base_url/JWT) — escalate to LLM oracle"
    return 1
  fi

  local resp conf pred_json pred_str
  resp="$(oracle_api_predict)"
  if [ -z "$resp" ]; then
    log "oracle predict unavailable — escalate to LLM oracle"
    return 1
  fi

  # §5.3: stash the engine's nearest_refs so the escalation path can inject them
  # into the LLM oracle prompt as a <USER_PAST_DECISIONS> block (the LLM-side
  # reasoning then sees the user's style). Empty/absent on cold start.
  ORACLE_NEAREST_REFS="$(printf '%s' "$resp" | jq -c '.nearest_refs // []' 2>/dev/null || echo '[]')"

  conf="$(printf '%s' "$resp" | jq -r '.confidence // 0' 2>/dev/null || echo 0)"
  # pred_json: compact JSON of the predicted value (for the answer card);
  # pred_str: the same value as a plain string (for the §5.1 answer.chosen /
  # oracle_predicted fields, which the server types as str).
  pred_json="$(printf '%s' "$resp" | jq -c '.predicted // empty' 2>/dev/null || true)"
  pred_str="$(printf '%s' "$resp" | jq -r '.predicted // empty' 2>/dev/null || true)"
  log "oracle predict: confidence=$conf threshold=$THRESHOLD"

  if [ -n "$pred_json" ] && [ "$pred_json" != "null" ] && fge "$conf" "$THRESHOLD"; then
    local ans_md
    ans_md="$(printf '# Oracle answer (auto)\n\nResolved by the per-user oracle confidence engine: confidence %s >= threshold %s (PRD §5.2). No LLM turn was spent.\n\n## Predicted answer\n\n```json\n%s\n```\n' "$conf" "$THRESHOLD" "$pred_json")"
    emit_answer "$ans_md"
    # Flat OracleRecordRequest body: answered_by MUST be "oracle" (the engine
    # auto-answered above threshold). The server folds this into the user's
    # recall history + calibration (§5.1/§5.2).
    oracle_api_record "$(jq -n --arg q "$QUESTION_BODY" --arg p "$pred_str" --arg c "$conf" \
      '{question_text: $q, answered_by: "oracle", answer: {chosen: $p, free_text: null}, oracle_predicted: $p, oracle_confidence: ($c | tonumber), human_overrode: false}')"
    log "auto-answered via oracle engine (confidence $conf >= $THRESHOLD)"
    return 0
  fi

  log "confidence below threshold — escalate to LLM oracle (Phase 5 will add richer routing)"
  return 1
}

# Record the LLM oracle's resolution after the fact (the §5.2 learning loop).
# The escalated/authoritative answer is the gold signal, so it is recorded as
# answered_by="human" (the server schema only permits "oracle"|"human"; the
# auto-engine path already owns "oracle"). The full answer markdown goes in the
# §5.1 answer.free_text row.
record_llm_resolution() {
  [ -f "$ANSWER_FILE" ] || { log "no answer file to record"; return 0; }
  oracle_api_record "$(jq -n --arg q "$QUESTION_BODY" --arg a "$(cat "$ANSWER_FILE")" \
    '{question_text: $q, answered_by: "human", answer: {chosen: null, free_text: $a}, oracle_predicted: null, human_overrode: null}')"
}

# ---------------------------------------------------------------------------
# Arm 1: claude-tmux — spawn a fresh claude, capture its answer
# ---------------------------------------------------------------------------
oracle_via_claude_tmux() {
  log "spawning claude in tmux for oracle answer"
  # The claude-tmux oracle implementation lives with the supervisor's tmux
  # harness; this driver composes $FULL_PROMPT for it. (Arm body unchanged.)
}

# ---------------------------------------------------------------------------
# Arm 2: openhands-conversation — delegate to ralph_oracle.sh
# ---------------------------------------------------------------------------
oracle_via_openhands() {
  log "delegating to ralph_oracle.sh (openhands-conversation arm)"
  RALPH_OH_JWT="$JWT" "$SCRIPT_DIR/ralph_oracle.sh" "$PROJECT_DIR" "$QUESTION_FILE"
}

# ---------------------------------------------------------------------------
# §5.3: inject the engine's nearest_refs into FULL_PROMPT as a
# <USER_PAST_DECISIONS> block so the LLM oracle arm sees the user's style.
# No-op when there is no history / the engine was unreachable (cold start).
# Matches the schema documented in prompts/oracle.md (the _make_ref projection:
# id, ts, project_id, question_text, category, chosen, similarity).
# ---------------------------------------------------------------------------
inject_past_decisions() {
  local refs="$ORACLE_NEAREST_REFS" n
  [ -n "$refs" ] || return 0
  n="$(printf '%s' "$refs" | jq 'length' 2>/dev/null || echo 0)"
  [ "${n:-0}" -gt 0 ] 2>/dev/null || return 0

  {
    printf '\n\n---\n\n'
    printf '<USER_PAST_DECISIONS>\n'
    printf 'The per-user oracle confidence engine returned these %s nearest past decisions for THIS user (most similar first). Mirror the consistent choice; see prompts/oracle.md.\n\n' "$n"
    printf '%s' "$refs" | jq -r '
      to_entries[]
      | "\(.key + 1). [similarity \(.value.similarity // 0)] (category: \(.value.category // "?")) "
        + "\"\(.value.question_text // "" | gsub("\n"; " "))\" -> chose: \(.value.chosen // "(none)")"
        + "  (project \(.value.project_id // "?"), \(.value.ts // "?"))"
    ' 2>/dev/null || true
    printf '</USER_PAST_DECISIONS>\n'
  } >> "$FULL_PROMPT"
  log "injected <USER_PAST_DECISIONS> ($n refs) into oracle prompt"
}

# ---------------------------------------------------------------------------
# Phase 5 — escalation routing (PRD §3.4): below-threshold → the HUMAN.
#
# The driver does NOT auto-answer here (no LLM turn). It routes the pending
# question per `oracle_escalation_mode` and returns 0 (escalation is a
# successful resolution path, not a loop failure); the human's answer arrives
# asynchronously and writes answered/ + moves pending/ -> resolved/.
# ---------------------------------------------------------------------------

# Stable, deterministic round_id from the question filename — correlates the
# answer round back. e.g. Q-20260531T...-iter50.md -> qr_Q-20260531T..._iter50
ROUND_ID="qr_$(printf '%s' "$(basename "$QUESTION_FILE" .md)" | tr -c 'A-Za-z0-9_-' '_')"
ROUNDS_DIR="$RALPH_DIR/questions/rounds"

# Build a schema-valid pockethands.question.v1 round (origin ralph_inloop) from
# the Ralph Q-*.md: the "# Question" paragraph becomes the q1 prompt; each
# numbered line under "## Options I considered" becomes a selectable option;
# the app always renders an "Other" free-text row (allowOther:true). Matches
# server/questions/models.py::QuestionRound.
build_inloop_round() {
  local prompt opts_json
  prompt="$(awk '
    /^# Question[[:space:]]*$/ {grab=1; next}
    /^#/ && grab {grab=0}
    grab {print}
  ' "$QUESTION_FILE" 2>/dev/null | sed '/^[[:space:]]*$/d' | head -20)"
  [ -n "$prompt" ] || prompt="A Ralph iteration needs a decision (see the question detail)."

  opts_json="$(awk '
    /^## Options I considered[[:space:]]*$/ {grab=1; next}
    /^##/ && grab {grab=0}
    grab && /^[0-9]+\./ {sub(/^[0-9]+\.[[:space:]]*/, ""); print}
  ' "$QUESTION_FILE" 2>/dev/null \
    | jq -R -s -c 'split("\n") | map(select(length>0))
        | to_entries | map({id: ("o" + (((.key)+1)|tostring)), label: .value, description: null})' \
    2>/dev/null || echo '[]')"
  [ -n "$opts_json" ] && [ "$opts_json" != "null" ] || opts_json='[]'

  jq -n \
    --arg rid "$ROUND_ID" \
    --arg conv "$CONV_ID" \
    --arg proj "$PROJECT_ID" \
    --arg prompt "$prompt" \
    --argjson opts "$opts_json" \
    '{
      schema: "pockethands.question.v1",
      round_id: $rid,
      origin: "ralph_inloop",
      conversation_id: $conv,
      ralph_project_id: (if $proj == "" then null else $proj end),
      questions: [
        { id: "q1", header: "Ralph Q", prompt: $prompt,
          multiSelect: false, options: $opts, allowOther: true }
      ]
    }'
}

# Persist the round JSON artifact (consumed by the live chat card + dashboard).
# Echoes the file path on success; empty on failure (non-fatal).
persist_round() {
  mkdir -p "$ROUNDS_DIR" 2>/dev/null || return 0
  local round_file="$ROUNDS_DIR/$(basename "$QUESTION_FILE" .md).round.json"
  if build_inloop_round > "$round_file" 2>/dev/null; then
    printf '%s' "$round_file"
  else
    log "round build failed (non-fatal)"
  fi
}

# Presence probe for the `both` branch (§3.4). Best-effort GET against the
# presence endpoint (a later tracker item). 0 => app/conversation OPEN (chat);
# non-zero => unknown/closed (async — NEVER drop a question).
presence_open() {
  oracle_api_ready || return 1
  [ -n "$CONV_ID" ] || return 1
  local resp open
  resp="$(curl -sS --max-time 5 -X GET \
    "$BASE_URL/api/v1/presence/heartbeat?conversation_id=$CONV_ID" \
    -H "Authorization: Bearer $JWT" 2>/dev/null || true)"
  [ -n "$resp" ] || return 1
  open="$(printf '%s' "$resp" | jq -r '.open // .present // false' 2>/dev/null || echo false)"
  [ "$open" = "true" ]
}

# Emit the round into the live conversation event stream so the Phase-2 widget
# renders a tappable card (answered via /conversation/{id}/answer-round). The
# live emit surface lands with the Flutter render task; until then this 404s,
# returns non-zero, and the caller falls back to async (never drops the Q).
emit_chat_round() {
  local round_json="$1"
  oracle_api_ready || return 1
  [ -n "$CONV_ID" ] || return 1
  curl -sS --max-time 15 -X POST \
    "$BASE_URL/api/v1/conversation/$CONV_ID/question-round" \
    -H "Authorization: Bearer $JWT" \
    -H 'Content-Type: application/json' \
    -d "$round_json" 2>/dev/null >/dev/null
}

# Fire the async push (Phase 7 adds POST /api/v1/ralph/notify). Best-effort and
# always returns 0 — a missing push surface logs a no-op; the question still
# surfaces on the dashboard, so it is never lost.
fire_async_push() {
  oracle_api_ready || { log "push: oracle API not configured — no-op"; return 0; }
  [ -n "$PROJECT_ID" ] || { log "push: no project_id — no-op"; return 0; }
  if curl -sS --max-time 10 -X POST \
       "$BASE_URL/api/v1/ralph/notify" \
       -H "Authorization: Bearer $JWT" \
       -H 'Content-Type: application/json' \
       -d "$(jq -n --arg p "$PROJECT_ID" --arg r "$ROUND_ID" \
         '{event: "ralph_question", project_id: $p, detail: {round_id: $r}}')" \
       2>/dev/null >/dev/null; then
    log "async push fired (ralph_question, project=$PROJECT_ID)"
  else
    log "push unavailable (Phase 7 not wired) — no-op; question stays on dashboard"
  fi
}

# Best-effort pause: mirror the loop's own `awaiting_human` status so the
# dashboard reflects the pause. The pending Q-*.md already surfaces via
# /api/v1/ralph/status; the human answers it later.
set_loop_awaiting_human() {
  [ -f "$STATE_PATH" ] || return 0
  local tmp qbase; tmp="$(mktemp)"; qbase="$(basename "$QUESTION_FILE")"
  if jq --arg q "$qbase" \
       '.status = "awaiting_human" | .blocked_on_question = $q' \
       "$STATE_PATH" > "$tmp" 2>/dev/null; then
    mv "$tmp" "$STATE_PATH"
    log "loop status -> awaiting_human (blocked_on_question=$qbase)"
  else
    rm -f "$tmp"
  fi
}

# Route a below-threshold question to the human per ESCALATION_MODE. Always
# returns 0 (escalation handled — not a failure).
escalate_to_human() {
  local branch round_file presence="n/a"
  round_file="$(persist_round)"

  case "$ESCALATION_MODE" in
    chat)  branch="chat" ;;
    async) branch="async" ;;
    both)
      if presence_open; then branch="chat"; presence="open"
      else branch="async"; presence="unknown"; fi
      ;;
  esac

  # AUDIT: one structured line per routing decision (round_id, mode, chosen
  # branch, presence) so a dropped/misrouted question is diagnosable.
  log "escalate routing: round_id=$ROUND_ID mode=$ESCALATION_MODE branch=$branch presence=$presence conversation=${CONV_ID:-<none>}"

  if [ "$branch" = "chat" ]; then
    if [ -n "$round_file" ] && emit_chat_round "$(cat "$round_file" 2>/dev/null)"; then
      log "chat: emitted ralph_inloop question round into conversation $CONV_ID (answering resumes the loop)"
      return 0
    fi
    log "chat: live emit surface unavailable — falling back to async (never drop the question)"
    branch="async"
  fi

  # async (or chat fallback): pause + push + leave pending for the dashboard.
  set_loop_awaiting_human
  fire_async_push
  log "async: question paused awaiting_human + on dashboard (pending/$(basename "$QUESTION_FILE"))"
  return 0
}

# ---------------------------------------------------------------------------
# Main: predict pre-step → (auto-answer ≥ threshold) or (escalate to human)
# ---------------------------------------------------------------------------
main() {
  if oracle_prestep; then
    # Auto-answered ≥ threshold (answered/ written + recorded). Done.
    exit 0
  fi

  # Below threshold → route to the human per oracle_escalation_mode (§3.4).
  # The legacy LLM-oracle arms (oracle_via_claude_tmux / oracle_via_openhands /
  # inject_past_decisions / record_llm_resolution) are SUPERSEDED by this
  # routing and are no longer on the resolution path.
  escalate_to_human
}

main "$@"
