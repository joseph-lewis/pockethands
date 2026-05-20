#!/usr/bin/env bash
# report.sh — synthesize Ralph state into a human-readable morning report.
#
# Usage:
#   bash ~/.cursor/skills/ralph-progress/scripts/report.sh [--project-root PATH] [--json]
#
# Read-only. Never modifies anything in .ralph/.

set -uo pipefail

SCRIPT_NAME="$(basename "$0")"
PROJECT_ROOT=""
JSON_MODE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --json) JSON_MODE=1; shift ;;
    -h|--help)
      echo "Usage: $SCRIPT_NAME [--project-root PATH] [--json]"
      exit 0
      ;;
    *) echo "[$SCRIPT_NAME] unknown flag: $1" >&2; exit 2 ;;
  esac
done

# Find project root (nearest .ralph ancestor or $PWD)
if [[ -z "$PROJECT_ROOT" ]]; then
  d="$PWD"
  while [[ "$d" != "/" ]]; do
    if [[ -d "$d/.ralph" ]]; then PROJECT_ROOT="$d"; break; fi
    d="$(dirname "$d")"
  done
fi

if [[ -z "$PROJECT_ROOT" || ! -d "$PROJECT_ROOT/.ralph" ]]; then
  echo "[$SCRIPT_NAME ERROR] No .ralph/ found at $PROJECT_ROOT — pass --project-root or cd into a Ralph project" >&2
  exit 2
fi

PROJECT_ROOT="$(cd "$PROJECT_ROOT" && pwd)"
R="$PROJECT_ROOT/.ralph"

# Color codes
if [[ -t 1 ]]; then
  RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; BLUE=$'\033[34m'
  CYAN=$'\033[36m'; BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; BOLD=""; DIM=""; RESET=""
fi

# ----- JSON mode: emit raw state + computed fields and exit -----
if [[ "$JSON_MODE" -eq 1 ]]; then
  python3 -c "
import json, os, glob, re, subprocess
R = '$R'
state = json.load(open(R + '/state.json')) if os.path.exists(R + '/state.json') else {}
cfg = json.load(open(R + '/config.json'))
pending = sorted(glob.glob(R + '/questions/pending/*.md'))
answered = sorted(glob.glob(R + '/questions/answered/*.md'))
resolved = sorted(glob.glob(R + '/questions/resolved/*.md'))
iter_dirs = sorted(glob.glob(R + '/iterations/iter-*'))
last_iter = iter_dirs[-1] if iter_dirs else None
out = {
    'project_root': '$PROJECT_ROOT',
    'state': state,
    'runner_kind': cfg.get('runner', {}).get('kind', 'python'),
    'sentinel_enabled': cfg.get('sentinel', {}).get('enabled', False),
    'pending_questions': len(pending),
    'answered_questions': len(answered),
    'resolved_questions': len(resolved),
    'iterations_run': len(iter_dirs),
    'last_iter_dir': last_iter,
}
print(json.dumps(out, indent=2))
"
  exit 0
fi

# ----- Human-readable report -----

# Helpers
header() { printf "\n${BOLD}${BLUE}━━━ %s ━━━${RESET}\n" "$*"; }
ok()     { printf "  ${GREEN}✓${RESET} %s\n" "$*"; }
warn()   { printf "  ${YELLOW}⚠${RESET} %s\n" "$*"; }
fail()   { printf "  ${RED}✗${RESET} %s\n" "$*"; }
attn()   { printf "  ${RED}🔴${RESET} %s\n" "$*"; }
info()   { printf "  ${DIM}·${RESET} %s\n" "$*"; }
field()  { printf "  ${CYAN}%-18s${RESET} %s\n" "$1:" "$2"; }

# Read state.json
CURRENT_ITER="?"; TOTAL_ITERS="?"; CONSEC_FAILS="?"; COMPLETED="?"; TOTAL="?"
LOOP_STATUS="unknown"; QUESTIONS_RAISED=0; LAST_PID=""; STARTED_AT=""; LAST_ITER_AT=""; STOP_REQUESTED="false"
if [[ -f "$R/state.json" ]]; then
  eval "$(python3 -c "
import json
s = json.load(open('$R/state.json'))
def esc(v):
    return str(v).replace(\"'\", \"\\\\'\") if v is not None else ''
print(f\"CURRENT_ITER='{esc(s.get('current_iter', '?'))}'\")
print(f\"TOTAL_ITERS='{esc(s.get('total_iters_run', '?'))}'\")
print(f\"CONSEC_FAILS='{esc(s.get('consecutive_failures', '?'))}'\")
print(f\"COMPLETED='{esc(s.get('completed_tasks', '?'))}'\")
print(f\"TOTAL='{esc(s.get('total_tasks', '?'))}'\")
print(f\"LOOP_STATUS='{esc(s.get('status', 'unknown'))}'\")
print(f\"QUESTIONS_RAISED='{esc(s.get('questions_raised', 0))}'\")
print(f\"LAST_PID='{esc(s.get('last_pid', ''))}'\")
print(f\"STARTED_AT='{esc(s.get('started_at', ''))}'\")
print(f\"LAST_ITER_AT='{esc(s.get('last_iter_at', ''))}'\")
print(f\"STOP_REQUESTED='{esc(s.get('stop_requested', False)).lower()}'\")
")"
fi

# Read config.json
PROJECT_NAME="$(python3 -c "import json; print(json.load(open('$R/config.json')).get('project_name','(unknown)'))" 2>/dev/null)"
RUNNER_KIND="$(python3 -c "import json; print(json.load(open('$R/config.json')).get('runner',{}).get('kind','python'))" 2>/dev/null)"
SENTINEL_ON="$(python3 -c "import json; print(json.load(open('$R/config.json')).get('sentinel',{}).get('enabled',False))" 2>/dev/null)"
BRANCH="$(python3 -c "import json; print(json.load(open('$R/config.json')).get('branch','(unknown)'))" 2>/dev/null)"

# Is the loop process alive?
LOOP_ALIVE=0
if [[ -n "$LAST_PID" ]] && kill -0 "$LAST_PID" 2>/dev/null; then
  LOOP_ALIVE=1
fi

# Run banner
header "Ralph Progress Report"
field "Project" "$PROJECT_NAME"
field "Path" "$PROJECT_ROOT"
field "Branch" "$BRANCH"
field "Runner" "$RUNNER_KIND"
field "Sentinel" "$([ "$SENTINEL_ON" = "True" ] && echo "enabled" || echo "disabled")"
field "Started" "$STARTED_AT"
field "Last iter" "$LAST_ITER_AT"

# --- Timing & throughput ---
# Compute elapsed wall-clock time + per-iter mtimes from iter-NNN dirs.
TIMING_BLOCK="$(python3 <<PYEOF
import os, glob, datetime, re

R = "$R"
started = "$STARTED_AT"
last_iter_at = "$LAST_ITER_AT"
loop_status = "$LOOP_STATUS"

def parse_iso(s):
    if not s or s == "None":
        return None
    # Handle 'Z' suffix
    s2 = s.replace("Z", "+00:00")
    try:
        return datetime.datetime.fromisoformat(s2)
    except Exception:
        return None

def humanize(seconds):
    if seconds is None or seconds < 0:
        return "?"
    s = int(seconds)
    h, rem = divmod(s, 3600)
    m, sec = divmod(rem, 60)
    if h > 0:
        return f"{h}h {m}m {sec}s"
    if m > 0:
        return f"{m}m {sec}s"
    return f"{sec}s"

started_dt = parse_iso(started)
end_dt = parse_iso(last_iter_at) if loop_status in ("completed", "stopped", "blocked", "aborted_wrong_branch", "paused_oracle_failures") else datetime.datetime.now(datetime.timezone.utc)

elapsed_sec = None
if started_dt and end_dt:
    # If end_dt is timezone-naive (rare), assume UTC
    if end_dt.tzinfo is None:
        end_dt = end_dt.replace(tzinfo=datetime.timezone.utc)
    if started_dt.tzinfo is None:
        started_dt = started_dt.replace(tzinfo=datetime.timezone.utc)
    elapsed_sec = (end_dt - started_dt).total_seconds()

# Per-iter durations from agent.log mtime - prompt.md mtime (best proxy we have)
iter_durations = []
for d in sorted(glob.glob(R + "/iterations/iter-*")):
    prompt_p = os.path.join(d, "prompt.md")
    log_p = os.path.join(d, "agent.log")
    if os.path.exists(prompt_p) and os.path.exists(log_p):
        try:
            dur = os.path.getmtime(log_p) - os.path.getmtime(prompt_p)
            if dur >= 0 and dur < 86400:  # sanity cap at 24h per iter
                iter_durations.append(dur)
        except Exception:
            pass

label = "Elapsed" if loop_status == "completed" else "Elapsed so far"
if loop_status == "completed":
    print(f"  Total duration:    {humanize(elapsed_sec)}")
else:
    print(f"  {label}:      {humanize(elapsed_sec)}")

if iter_durations:
    avg = sum(iter_durations) / len(iter_durations)
    fastest = min(iter_durations)
    slowest = max(iter_durations)
    print(f"  Iters completed:   {len(iter_durations)}")
    print(f"  Avg per iter:      {humanize(avg)}")
    print(f"  Fastest iter:      {humanize(fastest)}")
    print(f"  Slowest iter:      {humanize(slowest)}")

    # ETA for in-flight loops
    if loop_status == "running":
        try:
            total = int("$TOTAL")
            done = int("$COMPLETED")
            remaining = total - done
            if remaining > 0:
                # Rough: avg per iter * remaining iters. Pessimistic vs optimistic both shown.
                eta_sec = remaining * avg
                print(f"  Est. time left:    ~{humanize(eta_sec)} ({remaining} tasks @ avg pace)")
        except Exception:
            pass
PYEOF
)"
echo "$TIMING_BLOCK"

# Status line
header "Status"
case "$LOOP_STATUS" in
  running)
    if [[ "$LOOP_ALIVE" -eq 1 ]]; then
      ok "Loop is RUNNING (pid $LAST_PID alive)"
    else
      warn "state.json says 'running' but pid $LAST_PID is dead — loop crashed or was killed externally"
    fi
    ;;
  completed)
    ok "Loop COMPLETED ✓ — all $TOTAL tracker tasks done"
    ;;
  stopped)
    warn "Loop STOPPED (user touched .ralph/STOP)"
    ;;
  blocked)
    attn "Loop BLOCKED — exceeded consecutive-failure threshold; needs attention"
    ;;
  *)
    info "Loop status: $LOOP_STATUS"
    ;;
esac

field "Progress" "$COMPLETED / $TOTAL tasks complete"
field "Iters run" "$TOTAL_ITERS"
field "Cons. failures" "$CONSEC_FAILS"
field "Stop requested?" "$STOP_REQUESTED"
field "Questions raised" "$QUESTIONS_RAISED (during whole run)"

# Recent activity
header "Recent activity (last 10 iters)"
if [[ -f "$R/iterations/runner.log" ]]; then
  tail -20 "$R/iterations/runner.log" | grep -E '^\[ralph\]' | tail -10
else
  info "(no runner.log yet)"
fi

# Pending questions (should be 0 in a healthy run)
header "Questions"
PENDING_COUNT=$(ls "$R/questions/pending/" 2>/dev/null | wc -l | tr -d ' ')
ANSWERED_COUNT=$(ls "$R/questions/answered/" 2>/dev/null | wc -l | tr -d ' ')
RESOLVED_COUNT=$(ls "$R/questions/resolved/" 2>/dev/null | wc -l | tr -d ' ')

if [[ "$PENDING_COUNT" -gt 0 ]]; then
  attn "$PENDING_COUNT pending question(s) — oracle hasn't gotten to these yet"
  for f in "$R/questions/pending"/*.md; do
    [[ -e "$f" ]] || continue
    info "  $(basename "$f")"
  done
fi

if [[ "$ANSWERED_COUNT" -gt 0 ]]; then
  ok "$ANSWERED_COUNT question(s) answered by oracle"
  # Use Python for robust frontmatter + content parsing (regex from bash is fragile)
  python3 <<PYEOF
import os, re, glob, textwrap

R = "$R"
files = sorted(glob.glob(R + "/questions/answered/*.md"))
seen_keys = set()

for f in files:
    name = os.path.basename(f)
    try:
        content = open(f).read()
    except Exception:
        continue

    # Frontmatter
    iter_n = "?"
    confidence = "?"
    sentinel = "n/a"
    asked_by = ""
    fm = re.match(r"^---\n(.*?)\n---", content, re.S)
    if fm:
        body = fm.group(1)
        for line in body.splitlines():
            if line.startswith("iter:"): iter_n = line.split(":",1)[1].strip()
            elif line.startswith("confidence:"): confidence = line.split(":",1)[1].strip()
            elif line.startswith("sentinel_verdict:"): sentinel = line.split(":",1)[1].strip()
            elif line.startswith("answers_question:"): asked_by = line.split(":",1)[1].strip()

    # Dedupe by the original question ID if present
    dedupe_key = asked_by or name
    if dedupe_key in seen_keys:
        continue
    seen_keys.add(dedupe_key)

    # Try multiple heading conventions for the original Q text
    q_text = ""
    for pat in [r"^#+\s*Question\s*\n+(.+?)(?=\n#+|\Z)",
                r"^##?\s*Original question\s*\n+(.+?)(?=\n#+|\Z)",
                r"^##?\s*The question\s*\n+(.+?)(?=\n#+|\Z)"]:
        m = re.search(pat, content, re.M | re.S)
        if m:
            q_text = m.group(1).strip()
            break

    # If we still don't have one, take the first non-frontmatter non-heading paragraph
    if not q_text:
        # Skip frontmatter
        after_fm = re.sub(r"^---\n.*?\n---\n?", "", content, count=1, flags=re.S)
        for para in after_fm.split("\n\n"):
            para = para.strip()
            if not para or para.startswith("#"):
                continue
            q_text = para
            break

    # Truncate to first 2 lines max
    q_summary = " ".join(q_text.split())[:140]
    if len(" ".join(q_text.split())) > 140:
        q_summary += "..."
    if not q_summary:
        q_summary = "(no question text found — see " + name + ")"

    print(f"    · iter {iter_n}, conf={confidence}, sentinel={sentinel}")
    print(f"      Q: {q_summary}")
    if confidence.lower() in ("low", "unknown"):
        print(f"      🔴 low-confidence — recommend reviewing {name}")
PYEOF
fi

if [[ "$PENDING_COUNT" -eq 0 && "$ANSWERED_COUNT" -eq 0 ]]; then
  ok "No questions raised during the run"
fi

# Failed iters (look at iter-NNN/exit_marker.txt for RALPH_ITER_FAIL)
header "Failed iterations"
fail_count=0
for d in "$R/iterations"/iter-*; do
  [[ -d "$d" ]] || continue
  if [[ -f "$d/exit_marker.txt" ]]; then
    marker=$(cat "$d/exit_marker.txt")
    if [[ "$marker" == "RALPH_ITER_FAIL" ]]; then
      fail_count=$((fail_count+1))
      iter_n="$(basename "$d")"
      # Try to find what task was attempted (last few lines of agent.log usually mention it)
      task="$(grep -oE 'task:.*' "$d/prompt.md" 2>/dev/null | head -1 | head -c 80 || echo '?')"
      fail "$iter_n: $task"
    fi
  fi
done
[[ "$fail_count" -eq 0 ]] && ok "No failed iters"

# Hangs (look for exit codes 124/125 in agent.log)
header "Hangs detected"
hang_count=0
for d in "$R/iterations"/iter-*; do
  [[ -d "$d" ]] || continue
  if grep -qE 'idle timeout|total timeout|hang_detector|HANG_STALL_SEC|HANG_TIMEOUT_SEC' "$d/agent.log" 2>/dev/null; then
    hang_count=$((hang_count+1))
    iter_n="$(basename "$d")"
    warn "$iter_n hung — oracle should have escalated; check questions/"
  fi
done
[[ "$hang_count" -eq 0 ]] && ok "No hangs"

# Sentinel review summary (if enabled)
if [[ "$SENTINEL_ON" == "True" ]]; then
  header "Sentinel reviews"
  # Use python for the aggregation — bash arithmetic gets confused by multi-line
  # grep -c output when piped.
  python3 <<PYEOF
import os, re, glob
R = "$R"
counts = {"critical": 0, "warning": 0, "passed": 0, "internal_error": 0, "sentinel_review": 0}
for d in sorted(glob.glob(R + "/iterations/iter-*")):
    log = os.path.join(d, "agent.log")
    if not os.path.exists(log):
        continue
    try:
        text = open(log, errors="ignore").read()
    except Exception:
        continue
    counts["critical"]       += len(re.findall(r"\\bcritical\\b", text, re.I))
    counts["warning"]        += len(re.findall(r"\\bwarning\\b", text, re.I))
    counts["passed"]         += len(re.findall(r"silentSuccess", text))
    counts["internal_error"] += len(re.findall(r"INTERNAL_ERROR", text))
    counts["sentinel_review"]+= len(re.findall(r"sentinel_review", text))
print(f"  · sentinel_review invocations: {counts['sentinel_review']}")
print(f"  · critical findings (log mentions): {counts['critical']}")
print(f"  · warning findings (log mentions):  {counts['warning']}")
print(f"  · silentSuccess (passed reviews):   {counts['passed']}")
if counts["internal_error"]:
    print(f"  · 🔴 INTERNAL_ERROR responses from Sentinel: {counts['internal_error']} — server-side issue")
PYEOF
fi

# Recent commits
header "Recent commits on $BRANCH"
if cd "$PROJECT_ROOT" 2>/dev/null; then
  commits=$(git log --oneline -20 "$BRANCH" 2>/dev/null)
  if [[ -n "$commits" ]]; then
    echo "$commits" | sed 's/^/  /'
  else
    info "(no commits or branch not found)"
  fi
fi

# Attention summary
header "Items needing attention"
attn_items=0
[[ "$PENDING_COUNT" -gt 0 ]] && { attn "$PENDING_COUNT unanswered question(s) still pending"; attn_items=$((attn_items+1)); }
[[ "$LOOP_STATUS" == "blocked" ]] && { attn "Loop is BLOCKED — needs human intervention"; attn_items=$((attn_items+1)); }
if [[ "$LOOP_STATUS" == "running" && "$LOOP_ALIVE" -eq 0 ]]; then
  attn "state says 'running' but pid is dead — loop probably crashed"
  attn_items=$((attn_items+1))
fi
[[ "$fail_count" -gt 0 ]] && { attn "$fail_count failed iter(s) — check guardrails.md for lessons"; attn_items=$((attn_items+1)); }
# Low-confidence oracle answers
low_conf=$(grep -lE 'confidence:\s*low' "$R/questions/answered/"*.md 2>/dev/null | wc -l | tr -d ' ')
[[ "$low_conf" -gt 0 ]] && { attn "$low_conf low-confidence oracle answer(s) — recommend review"; attn_items=$((attn_items+1)); }

if [[ "$attn_items" -eq 0 ]]; then
  ok "Nothing needs your attention 🎉"
fi

header "Useful next commands"
echo "  ${DIM}# Tail the live log:${RESET}"
echo "  tail -f $R/iterations/runner.log"
echo ""
echo "  ${DIM}# Full Q&A audit:${RESET}"
echo "  bash ~/.cursor/skills/ralph/scripts/ralph_questions.sh --all"
echo ""
echo "  ${DIM}# Stop the loop (graceful):${RESET}"
echo "  bash ~/.cursor/skills/ralph/scripts/ralph_stop.sh"
echo ""
echo "  ${DIM}# Or to see this report again:${RESET}"
echo "  bash ~/.cursor/skills/ralph-progress/scripts/report.sh"
echo ""
