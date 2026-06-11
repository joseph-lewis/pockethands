#!/usr/bin/env python3
"""
build_unified_loop.py — produce ONE prefix-agnostic _loop_inner.sh from
Homer's superset base + Ralph's runner-dispatch + push-notify grafts.

Strategy:
  * Homer's _loop_inner.sh is the BASE (it already has Oracle Prime, fallback_models,
    insecure_tls, _derive_check_url, MCP/context injection).
  * We genericize every HOMER_/homer_/.homer literal so the SAME file works in
    the homer/, ralph/ (mac proj + global) and WSL skill folders, by detecting
    PFX (homer|ralph) from $SCRIPT_DIR at runtime.
  * We graft in the two Ralph-only behaviours that Homer lacks:
       (a) the 4-arm  case "$RUNNER_KIND"  runner dispatch (python / claude-tmux /
           openhands-conversation / default) — Homer only had the single openai path.
       (b) push_notify()  (was ralph_notify) + its call sites.
  * Result is byte-identical everywhere; behaviour is selected purely by the
    project's own config.json (each tool's config only sets the keys it uses,
    and the other tool's blocks are no-ops).

This script is deterministic and re-runnable. It does NOT touch any deployed
file — it only writes /tmp/_loop_inner.unified.sh for review.
"""
import re
import sys

HOMER = "/Users/bigsms/.cursor/skills/homer/scripts/_loop_inner.sh"
RALPH = "/Users/bigsms/src/Projects/OpenHandApp/.cursor/skills/ralph/scripts/_loop_inner.sh"
OUT   = "/tmp/_loop_inner.unified.sh"

with open(HOMER) as f:
    src = f.read()
with open(RALPH) as f:
    ralph_src = f.read()

lines = src.split("\n")
print(f"[build] Homer base: {len(lines)} lines")

# ---------------------------------------------------------------------------
# STEP 1 — insert the PREFIX auto-detection header right after `cd "$PROJECT_ROOT"`.
# This defines PFX / PFX_UC / PROMPTS_DIR used by every later genericization.
# ---------------------------------------------------------------------------
PREFIX_HEADER = r'''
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
'''

out = []
inserted_header = False
for ln in lines:
    out.append(ln)
    if not inserted_header and ln.strip() == 'cd "$PROJECT_ROOT"':
        out.append(PREFIX_HEADER.rstrip("\n"))
        inserted_header = True
assert inserted_header, "FATAL: could not find `cd \"$PROJECT_ROOT\"` anchor"
src = "\n".join(out)
print("[build] inserted PREFIX header")

# ---------------------------------------------------------------------------
# STEP 2 — genericize literals. Order matters (do longer/more-specific first).
# All replacements are exact-string; we count each so the build is auditable.
# ---------------------------------------------------------------------------
def rep(s, a, b, label, expect_min=1):
    n = s.count(a)
    if n < expect_min:
        print(f"  [warn] '{label}': expected >= {expect_min} of {a!r}, found {n}")
    s2 = s.replace(a, b)
    print(f"  [rep] {label}: {n} × {a!r} -> {b!r}")
    return s2

# 2a. Sibling scripts: homer_X -> ${PFX}_X  (these are $SCRIPT_DIR/<name>)
src = rep(src, '"$SCRIPT_DIR/homer_runner.py"',          '"$SCRIPT_DIR/${PFX}_runner.py"',          "runner.py path")
src = rep(src, 'homer_answer_question.sh',               '${PFX}_answer_question.sh',               "answer_question.sh", expect_min=0)
src = rep(src, 'homer_archive_and_advance.sh',           '${PFX}_archive_and_advance.sh',           "archive_and_advance.sh", expect_min=0)
src = rep(src, 'homer_run.sh',                            '${PFX}_run.sh',                           "run.sh restart hint", expect_min=0)
src = rep(src, 'homer_stop.sh',                           '${PFX}_stop.sh',                          "stop.sh hint", expect_min=0)
src = rep(src, 'skills/homer/scripts',                    'skills/${PFX}/scripts',                   "skills path in hints", expect_min=0)
src = rep(src, 'skills/homer/docs',                       'skills/${PFX}/docs',                      "skills docs path", expect_min=0)

# 2b. State dir: .homer/ -> .${PFX}/  (functional relative paths + display)
src = rep(src, '.homer/', '.${PFX}/', "state dir .homer/ -> .${PFX}/", expect_min=10)

# 2c. Prompt dir env: $HOMER_PROMPTS -> $PROMPTS_DIR  (set in header from PFX)
src = rep(src, '$HOMER_PROMPTS', '$PROMPTS_DIR', "prompts dir var", expect_min=1)

# 2d. API key env var default + the bare-fallback env read.
#     API_KEY_ENV_VAR default "HOMER_API_KEY" -> "${PFX_UC}_API_KEY"
src = rep(src, '="HOMER_API_KEY"', '="${PFX_UC}_API_KEY"', "api_key_env default", expect_min=1)
#     The bare fallback `API_KEY="${HOMER_API_KEY:-}"` -> indirect read of ${PFX_UC}_API_KEY.
src = rep(src, 'API_KEY="${HOMER_API_KEY:-}"', 'API_KEY="${!_apikey_var:-}"', "api key bare fallback", expect_min=1)
#     The warn message mentioning HOMER_API_KEY.
src = rep(src, "or HOMER_API_KEY.", 'or ${PFX_UC}_API_KEY.', "api key warn msg", expect_min=1)
# (the `HOMER_API_KEY="$iter_api_key"` env-set is replaced wholesale by the
#  runner-dispatch graft in STEP 5, which uses `env "${PFX_UC}_API_KEY=..."`.)

# ---------------------------------------------------------------------------
# STEP 3 — MARKERS.
# The agent prints a marker (the prompt template tells it RALPH_/HOMER_). We
# extract it with a prefix-AGNOSTIC grep, then NORMALIZE it to THIS install's
# prefix ($PFX_UC). After that single normalization point, every downstream
# comparison can stay literal ${PFX_UC}_... — so we just swap HOMER_ -> ${PFX_UC}_
# everywhere EXCEPT the extraction grep itself.
# ---------------------------------------------------------------------------
# 3a. The extraction grep -> accept either prefix, then normalize.
OLD_GREP = "marker=\"$(grep -oE 'HOMER_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)' \"$ITER_LOG\" | tail -1 || true)\""
NEW_GREP = (
    "marker=\"$(grep -oE '(RALPH|HOMER)_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)' \"$ITER_LOG\" | tail -1 || true)\"\n"
    "  # Normalize whatever prefix the agent printed to THIS install's prefix so\n"
    "  # every downstream comparison can stay literal ${PFX_UC}_...\n"
    "  [[ -n \"$marker\" ]] && marker=\"${PFX_UC}_${marker#*_}\""
)
assert OLD_GREP in src, "FATAL: marker extraction grep not found verbatim"
src = src.replace(OLD_GREP, NEW_GREP)
print("  [rep] marker extraction grep -> prefix-agnostic + normalize")

# 3b. Now swap every remaining literal HOMER_<MARKER> -> ${PFX_UC}_<MARKER>.
#     (The extraction grep above is already prefix-agnostic and won't be touched
#      because it no longer contains a bare 'HOMER_<MARKER>' literal.)
for m in ("ITER_OK", "ITER_FAIL", "ALL_DONE", "WRONG_BRANCH", "BLOCKED",
          "QUESTION", "UNKNOWN", "API_OFFLINE", "ITER_DONE"):
    src = rep(src, f"HOMER_{m}", f"${{PFX_UC}}_{m}", f"marker HOMER_{m}", expect_min=0)

# 3c. Doc reference HOMER_QUOTA_AWARE_WATCHDOG.md -> ${PFX_UC}_QUOTA_AWARE_WATCHDOG.md
src = rep(src, "HOMER_QUOTA_AWARE_WATCHDOG.md", "${PFX_UC}_QUOTA_AWARE_WATCHDOG.md",
          "quota watchdog doc ref", expect_min=0)

# ---------------------------------------------------------------------------
# STEP 4 — auto-commit identity + synthesized_by + auto-skip signature.
# ---------------------------------------------------------------------------
src = rep(src, 'user.email=homer@local', 'user.email=${PFX}@local', "git author email", expect_min=0)
src = rep(src, 'user.name=homer',        'user.name=${PFX}',         "git author name", expect_min=0)
src = rep(src, 'homer(auto-iter-',       '${PFX}(auto-iter-',        "auto-commit subject", expect_min=0)
src = rep(src, 'synthesized_by: homer_', 'synthesized_by: ${PFX}_',  "synthesized_by", expect_min=0)
src = rep(src, 'auto-added by Homer',    'auto-added by ${PFX_UC}',  "auto-skip signature", expect_min=0)
src = rep(src, 'com.bigsms.homer-watchdog', 'com.bigsms.${PFX}-watchdog', "watchdog plist ref", expect_min=0)

# ---------------------------------------------------------------------------
# STEP 6 — GRAFT C: Ralph-only header config (claude-tmux + openhands runner
# vars + RUNNER_CLAUDE/RUNNER_OH paths). Inserted right after the RUNNER_PY line.
# These are inert when RUNNER_KIND is openai/python.
# ---------------------------------------------------------------------------
RUNNER_PY_LINE = 'RUNNER_PY="$SCRIPT_DIR/${PFX}_runner.py"'
assert RUNNER_PY_LINE in src, "FATAL: genericized RUNNER_PY line not found"
RALPH_RUNNER_CONFIG = RUNNER_PY_LINE + r'''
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
'''
src = src.replace(RUNNER_PY_LINE, RALPH_RUNNER_CONFIG, 1)
print("  [rep] grafted Ralph-only runner config (CLAUDE_*/OH_*/RUNNER_CLAUDE/RUNNER_OH)")

# ---------------------------------------------------------------------------
# STEP 7 — GRAFT B: push_notify() (was ralph_notify). Prefix-agnostic. Reads
# runner.openhands.* keys; a no-op when unconfigured (Homer configs lack them).
# Inserted right before `LOOP_BODY_SRC=` (after the prefix header).
# Call sites are added in STEP 8.
# ---------------------------------------------------------------------------
PUSH_NOTIFY_BLOCK = r'''# ──────────────────────────────────────────────────────────────────────────────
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

# push_notify <event> [detail]
#   event : ralph_question | ralph_halted | ralph_completed | ralph_advanced | ralph_waiting
push_notify() {
  local event="$1"
  local detail="${2:-}"
  command -v curl >/dev/null 2>&1 || return 0
  if [[ -z "$NOTIFY_BASE_URL" || "$NOTIFY_BASE_URL" == "null" \
     || -z "$NOTIFY_JWT" || "$NOTIFY_JWT" == "null" \
     || -z "$NOTIFY_PROJECT_ID" || "$NOTIFY_PROJECT_ID" == "null" ]]; then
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

'''
LOOP_BODY_ANCHOR = 'LOOP_BODY_SRC="$PROMPTS_DIR/loop_body.md"'
assert LOOP_BODY_ANCHOR in src, "FATAL: LOOP_BODY_SRC anchor (post-genericize) not found"
src = src.replace(LOOP_BODY_ANCHOR, PUSH_NOTIFY_BLOCK + LOOP_BODY_ANCHOR, 1)
print("  [rep] grafted push_notify() + config block")

# ---------------------------------------------------------------------------
# STEP 5 — GRAFT A: runner dispatch.
# Replace Homer's single-runner spawn (the warn + the openai python3 spawn) with
# a 4-arm `case "$RUNNER_KIND"`: openai|python (Homer's full flag set, kept
# verbatim incl insecure/mcp/context/prime/fallback) + claude-tmux + openhands-
# conversation (from Ralph) + default. The iter_*/flag arrays are already built
# above the replaced block, so the openai arm reuses them unchanged.
# ---------------------------------------------------------------------------
# The block we replace starts at the warn-if-unknown and ends at `agent_pid=$!`
# (the FIRST one — Homer's single spawn). We match it verbatim from the source.
OLD_SPAWN_START = '  if [[ "$RUNNER_KIND" != "openai" && "$RUNNER_KIND" != "python" ]]; then'
# Find the block: from OLD_SPAWN_START to the first '  agent_pid=$!' after it.
idx = src.index(OLD_SPAWN_START)
# the insecure/mcp/context/prime/fallback arrays live BETWEEN the warn and the
# spawn; we keep them. So we only replace (a) the warn block and (b) the spawn.
# Simpler: replace the warn block with nothing-meaningful and wrap the spawn in a case.
# (1) Drop the "not recognized by Homer" warn (the case's default arm handles unknown kinds).
WARN_BLOCK = (
    '  if [[ "$RUNNER_KIND" != "openai" && "$RUNNER_KIND" != "python" ]]; then\n'
    '    warn "runner.kind=\'$RUNNER_KIND\' is not recognized by Homer — using the openai runner anyway."\n'
    '  fi\n'
)
assert WARN_BLOCK in src, "FATAL: Homer warn block not found verbatim"
src = src.replace(WARN_BLOCK, "")
print("  [rep] removed Homer single-runner warn block")

# (2) Wrap the openai spawn in a `case`, prepending claude-tmux + openhands arms.
OLD_OPENAI_SPAWN = (
    '  local agent_pid\n'
    '  HOMER_API_KEY="$iter_api_key" \\\n'
    '    python3 "$RUNNER_PY" \\\n'
    '      --prompt-file "$prompt_file" \\\n'
    '      --workspace "$PROJECT_ROOT" \\\n'
    '      --endpoint "$iter_endpoint" \\\n'
    '      --model "$model_arg" \\\n'
    '      --api-key "$iter_api_key" \\\n'
    '      --max-rounds "$RUNNER_MAX_ROUNDS" \\\n'
    '      --max-tokens "$RUNNER_MAX_TOKENS" \\\n'
    '      --temperature "$RUNNER_TEMPERATURE" \\\n'
    '      ${insecure_flag[@]+"${insecure_flag[@]}"} \\\n'
    '      ${mcp_flag[@]+"${mcp_flag[@]}"} \\\n'
    '      ${context_flag[@]+"${context_flag[@]}"} \\\n'
    '      ${prime_flags[@]+"${prime_flags[@]}"} \\\n'
    '      ${fallback_flag[@]+"${fallback_flag[@]}"} \\\n'
    '      --verbose \\\n'
    '      > "$ITER_LOG" 2>&1 &\n'
    '  agent_pid=$!\n'
)
assert OLD_OPENAI_SPAWN in src, "FATAL: Homer openai spawn not found verbatim"

NEW_DISPATCH = r'''  # ── UNIFIED RUNNER DISPATCH ──────────────────────────────────────────────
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
'''
src = src.replace(OLD_OPENAI_SPAWN, NEW_DISPATCH)
print("  [rep] grafted 4-arm runner dispatch (openai|python / claude-tmux / openhands-conversation / default)")

# ---------------------------------------------------------------------------
# STEP 8 — push_notify CALL SITES. Insert at the 5 lifecycle points. We anchor
# on stable, genericized strings in each case arm. Each insertion is best-effort
# (expect_min via assert) and idempotent within this single build.
# ---------------------------------------------------------------------------
def insert_after(s, anchor, inject, label):
    if anchor not in s:
        print(f"  [warn] notify call '{label}': anchor not found — SKIPPED")
        return s
    s2 = s.replace(anchor, anchor + inject, 1)
    print(f"  [rep] notify call '{label}': inserted")
    return s2

# (a) ALL tasks complete (pre-loop all-done short-circuit). Anchor: the
#     "all $checked tasks complete" / final ALL_DONE state write. Homer's main
#     ${PFX_UC}_ALL_DONE case arm is the reliable anchor.
src = insert_after(
    src,
    '    ${PFX_UC}_ALL_DONE)\n',
    '      push_notify ralph_completed "iter $iter reports ALL DONE" 2>/dev/null || true\n',
    "ALL_DONE -> ralph_completed",
)

# (b) network/quota wait. Homer routes BOTH overnight outages and quota/rate-limit
#     waits through _wait_for_api, which sets status=waiting_for_network. Anchor
#     the notify there so the user gets a "waiting, will auto-resume" push.
src = insert_after(
    src,
    '  json_set "$STATE" "status" "waiting_for_network"\n',
    '  push_notify ralph_waiting "endpoint unreachable (network/quota) — waiting, will auto-resume when available" 2>/dev/null || true\n',
    "waiting_for_network -> ralph_waiting",
)

# (c) consecutive-failures halt. Anchor: the paused_max_failures status write.
src = insert_after(
    src,
    'json_set "$STATE" "status" "paused_max_failures"\n',
    '      push_notify ralph_halted "iter $iter: consecutive failures hit the cap — loop paused" 2>/dev/null || true\n',
    "paused_max_failures -> ralph_halted",
)

# (d) question raised. We deliberately do NOT push on every question — an
# oracle-answerable question is auto-resolved with no human action and must stay
# silent. Only a genuinely user-blocking question (the loop halts awaiting a
# human) warrants a phone push, so we inject a ralph_halted push INTO the
# user-blocking halt branch instead. Anchor: the awaiting_human status write in
# that branch. (Pre-2026-06-12 this injected an unconditional ralph_question
# push at the case-arm top, which pushed "Autopilot has a question" for every
# oracle-answerable question — the bug this fixes.)
src = insert_after(
    src,
    '        json_set "$STATE" "status" "awaiting_human"\n'
    '        json_set "$STATE" "blocked_on_question" "\\"$newest_pending_q\\""\n',
    '        _q_summary="$(grep -E \'^question:\' "$newest_pending_q" 2>/dev/null | head -1 | sed \'s/^question:[[:space:]]*//\' | cut -c1-140 || true)"\n'
    '        [[ -z "$_q_summary" ]] && _q_summary="iter $iter needs your input to continue"\n'
    '        push_notify ralph_halted "$_q_summary" 2>/dev/null || true\n',
    "QUESTION user-blocking -> ralph_halted",
)

# ---------------------------------------------------------------------------
# FINAL — write + report.
# ---------------------------------------------------------------------------
with open(OUT, "w") as f:
    f.write(src)
print(f"[build] FINAL wrote → {OUT} ({len(src.splitlines())} lines)")
# Residual-prefix audit: any STILL-literal HOMER_/homer that we missed?
import re as _re
resid = [(i+1, l) for i, l in enumerate(src.split("\n"))
         if _re.search(r'HOMER_|homer_|\.homer/|homer@|by Homer|/homer/|homer\(auto', l)]
print(f"[audit] residual homer/HOMER literals: {len(resid)}")
for ln, l in resid[:40]:
    print(f"   L{ln}: {l.strip()[:110]}")

