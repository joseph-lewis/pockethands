#!/usr/bin/env bash
# _verify_complete.sh — POST-LOOP REQUIREMENTS-VERIFICATION GATE (2026-06-07)
#
# Shared by ralph + homer (+ gocode autopilot via the synced _loop_inner.sh).
# Byte-identical across all installs; behaviour selected ONLY by config.json.
#
# WHAT IT DOES
#   When a loop reaches "all tracker tasks checked", the loop USED to just say
#   "complete" and exit — with NO check that the code actually satisfies the PRD.
#   This script closes that gap: it asks the ORACLE (a fresh-context, usually
#   higher-tier model) to compare the PRD/spec against the REAL git diff the loop
#   produced, and to either:
#       (a) APPROVE   — requirements met, loop exits clean; or
#       (b) REOPEN    — emit a list of unmet/partial requirements, which we append
#                       to the tracker as new `- [ ]` tasks so the loop keeps going.
#
#   It reuses the EXISTING, proven oracle path (${PFX}_answer_question.sh) so it
#   works for BOTH engines (Ralph=cursor-agent, Homer=OpenAI runner) with zero
#   new model-calling code.
#
# CONTRACT (exit codes — read by _loop_inner.sh)
#   0  -> APPROVED (or gate disabled / not applicable): the loop may exit complete.
#   10 -> REOPENED: new tasks were appended to the tracker; the loop MUST continue.
#   1  -> hard error (treat as APPROVED-by-default so we never trap a finished loop).
#
# CONFIG (.${PFX}/config.json -> loop.*)
#   verify_on_complete   bool   default false. Master switch.
#   verify_max_passes    int    default 1. Max REOPEN cycles before forcing exit
#                               (prevents an over-eager oracle from looping forever).
#
# REQUIRED ENV (passed by _loop_inner.sh, which already has them):
#   PROJECT_ROOT CONFIG STATE TRACKER PFX PFX_UC LOG_DIR SCRIPT_DIR
#
# This file NEVER calls the model directly and NEVER uses claude -p / the API.
# The oracle it invokes runs through the same interactive/PTY-or-OAI path the
# rest of the loop uses. (Golden-rule safe.)

set -uo pipefail

# ---- resolve helpers + env -------------------------------------------------
_VC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_DIR="${SCRIPT_DIR:-$_VC_DIR}"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh" 2>/dev/null || true
set +e   # never let errexit trap a finished loop

PFX="${PFX:-ralph}"
PFX_UC="${PFX_UC:-$(printf '%s' "$PFX" | tr '[:lower:]' '[:upper:]')}"
PROJECT_ROOT="${PROJECT_ROOT:-$PWD}"
CONFIG="${CONFIG:-.$PFX/config.json}"
STATE="${STATE:-.$PFX/state.json}"
TRACKER="${TRACKER:-.$PFX/tracker.md}"
LOG_DIR="${LOG_DIR:-.$PFX/logs}"

cd "$PROJECT_ROOT" 2>/dev/null || { echo "[verify] cannot cd $PROJECT_ROOT"; exit 1; }

_vc_say() { printf '[verify] %s\n' "$*"; }

# _vc_blank VAR -> true (rc 0) if the value is empty or whitespace-only.
# IMPORTANT: do NOT use bash global substitution ("${var// }") for this on large
# values — on multi-KB multibyte strings (a 54KB PRD, a big diff, a scraped agent
# log) "${var// }" is pathologically slow (O(n^2)-ish, spins in wcslen) and can
# hang the verify gate for many minutes, wedging queue auto-advance. (Observed
# 2026-06-10: a 54KB PRD hung _verify_complete.sh ~20min at 100% CPU.) Use a fast
# regex test that scans for the FIRST non-space char and short-circuits.
_vc_blank() {
  # No glob/substitution; bash regex stops at the first non-space match.
  [[ "$1" =~ [^[:space:]] ]] && return 1 || return 0
}

# json_get may come from _common.sh; provide a tiny fallback if not.
if ! declare -f json_get >/dev/null 2>&1; then
  json_get() {
    python3 -c "
import json,sys
try:
    d=json.load(open('$1'))
except Exception:
    print(''); sys.exit(0)
cur=d
for k in '$2'.split('.'):
    if isinstance(cur,dict) and k in cur: cur=cur[k]
    else: print(''); sys.exit(0)
print(cur if cur is not None else '')
" 2>/dev/null
  }
fi

# ---- gate: is verification enabled? ----------------------------------------
VERIFY_ON="$(json_get "$CONFIG" loop.verify_on_complete)"
# Normalise: json_get (python) prints booleans as True/False; accept both forms.
VERIFY_ON="$(printf '%s' "$VERIFY_ON" | tr '[:upper:]' '[:lower:]')"
case "$VERIFY_ON" in
  true|1|yes|on) : ;;
  *) _vc_say "verify_on_complete is off — skipping post-loop verification."; exit 0 ;;
esac

VERIFY_MAX="$(json_get "$CONFIG" loop.verify_max_passes)"
[[ "$VERIFY_MAX" =~ ^[0-9]+$ ]] || VERIFY_MAX=1
(( VERIFY_MAX < 1 )) && VERIFY_MAX=1

# How many verification REOPEN cycles have we already spent this run?
VERIFY_DONE="$(json_get "$STATE" verify_passes_done)"
[[ "$VERIFY_DONE" =~ ^[0-9]+$ ]] || VERIFY_DONE=0
if (( VERIFY_DONE >= VERIFY_MAX )); then
  _vc_say "verify budget exhausted ($VERIFY_DONE/$VERIFY_MAX) — accepting completion as-is."
  exit 0
fi

# ---- locate the PRD/spec the loop ran --------------------------------------
PRD_PATH="$(json_get "$STATE" running_prd_path)"
PRD_TEXT=""
if [[ -n "$PRD_PATH" && -f "$PRD_PATH" ]]; then
  PRD_TEXT="$(cat "$PRD_PATH" 2>/dev/null)"
elif [[ -f "$TRACKER" ]]; then
  # No standalone PRD recorded — the tracker itself is the spec.
  PRD_TEXT="$(cat "$TRACKER" 2>/dev/null)"
fi
if _vc_blank "$PRD_TEXT"; then
  _vc_say "no PRD/tracker text found — nothing to verify against; accepting."
  exit 0
fi

# ---- gather the REAL work product: a diff summary --------------------------
# We summarise (not full diff) to keep the oracle prompt bounded. The loop start
# ref is recorded at init as state.start_commit; fall back to "first commit of
# this branch" then to HEAD~ if unknown.
START_REF="$(json_get "$STATE" start_commit)"
if [[ -z "$START_REF" ]]; then
  START_REF="$(git merge-base HEAD @{upstream} 2>/dev/null || true)"
fi
DIFF_STAT=""
CHANGED_FILES=""
if git rev-parse --git-dir >/dev/null 2>&1; then
  if [[ -n "$START_REF" ]] && git rev-parse --verify "$START_REF" >/dev/null 2>&1; then
    DIFF_STAT="$(git diff --stat "$START_REF"..HEAD 2>/dev/null | tail -60)"
    CHANGED_FILES="$(git diff --name-only "$START_REF"..HEAD 2>/dev/null | head -200)"
  else
    DIFF_STAT="$(git log --oneline -20 2>/dev/null; echo '---'; git diff --stat HEAD~5..HEAD 2>/dev/null | tail -40)"
    CHANGED_FILES="$(git diff --name-only HEAD~10..HEAD 2>/dev/null | head -200)"
  fi
fi
_vc_blank "$CHANGED_FILES" && CHANGED_FILES="(no changed-files list available)"
_vc_blank "$DIFF_STAT" && DIFF_STAT="(no diff stat available)"

# ---- build the verification question for the oracle -------------------------
QDIR=".$PFX/questions/pending"
ADIR=".$PFX/questions/answered"
mkdir -p "$QDIR" "$ADIR"
TS="$(date +%Y%m%d-%H%M%S)"
QFILE="$QDIR/Q-verify-$TS.md"

# The oracle MUST reply with a machine-parseable verdict on the FIRST line.
{
  echo "# POST-LOOP REQUIREMENTS VERIFICATION"
  echo
  echo "All tracker tasks are checked off. Before this loop is allowed to exit as"
  echo "COMPLETE, verify the ACTUAL code produced satisfies the requirements below."
  echo "You are a fresh-context reviewer; do NOT assume the worker did it right."
  echo
  echo "## YOUR REQUIRED OUTPUT FORMAT (strict)"
  echo "Line 1 MUST be exactly one of:"
  echo "    VERDICT: SATISFIED"
  echo "    VERDICT: REOPEN"
  echo
  echo "If REOPEN, follow with a markdown checklist of the SPECIFIC unmet or"
  echo "partially-met requirements, one per line, each as a concrete actionable"
  echo "task starting with '- [ ] '. Keep each task small and verifiable. Do NOT"
  echo "re-list requirements that are already satisfied. If everything is met,"
  echo "output ONLY 'VERDICT: SATISFIED'."
  echo
  echo "## REQUIREMENTS / PRD"
  echo '```'
  printf '%s\n' "$PRD_TEXT" | head -400
  echo '```'
  echo
  echo "## WHAT THE LOOP ACTUALLY CHANGED (git diff stat)"
  echo '```'
  printf '%s\n' "$DIFF_STAT"
  echo '```'
  echo
  echo "## CHANGED FILES"
  echo '```'
  printf '%s\n' "$CHANGED_FILES"
  echo '```'
  echo
  echo "Inspect the changed files in the repo as needed to confirm each requirement"
  echo "is genuinely implemented (not just claimed). Be strict but fair: only REOPEN"
  echo "for requirements that are actually missing or broken, not for style nits."
} > "$QFILE"

_vc_say "pass $((VERIFY_DONE+1))/$VERIFY_MAX — asking oracle to verify code vs requirements…"
json_set "$STATE" "last_verify_at" "\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"" 2>/dev/null || true

# ---- invoke the oracle via the EXISTING proven path ------------------------
ANSWER_LOG="$LOG_DIR/verify-$TS.log"
mkdir -p "$LOG_DIR"
bash "$SCRIPT_DIR/${PFX}_answer_question.sh" \
  --project-root "$PROJECT_ROOT" \
  --question "$QFILE" >> "$ANSWER_LOG" 2>&1
ORACLE_RC=$?

# The answer file lands in answered/ with the same basename (per answer_question.sh).
AFILE="$ADIR/$(basename "$QFILE")"
ANSWER_TEXT=""
[[ -f "$AFILE" ]] && ANSWER_TEXT="$(cat "$AFILE" 2>/dev/null)"
# Some installs append the answer INTO the question file instead; check both.
{ _vc_blank "$ANSWER_TEXT" && [[ -f "$QFILE" ]]; } && ANSWER_TEXT="$(cat "$QFILE" 2>/dev/null)"
# Last resort: scrape the oracle run log.
_vc_blank "$ANSWER_TEXT" && ANSWER_TEXT="$(cat "$ANSWER_LOG" 2>/dev/null)"

if (( ORACLE_RC != 0 )) && _vc_blank "$ANSWER_TEXT"; then
  _vc_say "oracle verification call failed (rc=$ORACLE_RC) and no answer — accepting completion (fail-open)."
  exit 0
fi

# ---- parse the verdict -----------------------------------------------------
# Find the VERDICT line (first match wins). Case-insensitive, tolerant of
# leading markdown/spaces.
VERDICT="$(printf '%s\n' "$ANSWER_TEXT" | grep -ioE 'VERDICT:[[:space:]]*(SATISFIED|REOPEN)' | head -1 | grep -ioE '(SATISFIED|REOPEN)' | tr '[:lower:]' '[:upper:]')"

if [[ "$VERDICT" == "SATISFIED" ]]; then
  _vc_say "oracle VERDICT: SATISFIED — requirements met. Loop may complete. ✓"
  json_set "$STATE" "verify_last_verdict" "\"satisfied\"" 2>/dev/null || true
  exit 0
fi

if [[ "$VERDICT" != "REOPEN" ]]; then
  # Oracle didn't follow the format. Be conservative: do NOT trap the loop —
  # accept completion, but record that the verdict was unparseable so a human
  # can review the answer file.
  _vc_say "oracle verdict unparseable — accepting completion (fail-open). See $AFILE"
  json_set "$STATE" "verify_last_verdict" "\"unparseable\"" 2>/dev/null || true
  exit 0
fi

# ---- REOPEN: extract the new tasks and append to the tracker ---------------
# Pull every '- [ ] ...' line that appears AFTER the VERDICT line.
NEW_TASKS="$(printf '%s\n' "$ANSWER_TEXT" \
  | awk 'BEGIN{seen=0} /VERDICT:[[:space:]]*REOPEN/{seen=1; next} seen==1 && /^[[:space:]]*-[[:space:]]*\[[[:space:]]\]/{print}')"

# Strip any accidental already-checked items; keep only unchecked.
NEW_TASKS="$(printf '%s\n' "$NEW_TASKS" | grep -E '^[[:space:]]*-[[:space:]]*\[[[:space:]]\]' || true)"

if _vc_blank "$NEW_TASKS"; then
  # REOPEN but no actionable tasks parsed — don't loop forever on nothing.
  _vc_say "oracle said REOPEN but emitted no '- [ ]' tasks — accepting completion to avoid an empty loop. See $AFILE"
  json_set "$STATE" "verify_last_verdict" "\"reopen-empty\"" 2>/dev/null || true
  exit 0
fi

N_NEW="$(printf '%s\n' "$NEW_TASKS" | grep -c '.' )"
{
  echo ""
  echo "<!-- post-loop verification REOPEN ($TS): oracle found $N_NEW unmet requirement(s) -->"
  printf '%s\n' "$NEW_TASKS"
} >> "$TRACKER"

VERIFY_DONE=$((VERIFY_DONE+1))
json_set "$STATE" "verify_passes_done" "$VERIFY_DONE" 2>/dev/null || true
json_set "$STATE" "verify_last_verdict" "\"reopen\"" 2>/dev/null || true
json_set "$STATE" "status" "\"running\"" 2>/dev/null || true

_vc_say "oracle VERDICT: REOPEN — appended $N_NEW new task(s) to tracker; loop will continue. (pass $VERIFY_DONE/$VERIFY_MAX)"
exit 10
