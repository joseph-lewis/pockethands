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

# ----- JSON mode: emit the FULL structured report and exit -----
# Shape matches POCKETHANDS_RALPH_ON_SERVER_PLAN.md §5.2 /ralph/progress response.
# Pockethands server invokes this via `report.sh --project-root <ws> --json`.
if [[ "$JSON_MODE" -eq 1 ]]; then
  PROJECT_ROOT="$PROJECT_ROOT" R="$R" python3 <<'PYEOF'
import json, os, glob, re, subprocess, datetime

PROJECT_ROOT = os.environ['PROJECT_ROOT']
R = os.environ['R']

def safe_json_load(p, default=None):
    try:
        return json.load(open(p))
    except Exception:
        return default if default is not None else {}

def parse_iso(s):
    if not s: return None
    try:
        return datetime.datetime.fromisoformat(str(s).replace('Z', '+00:00'))
    except Exception:
        return None

state = safe_json_load(R + '/state.json')
cfg   = safe_json_load(R + '/config.json')

# ---- Header ----
runner_kind     = cfg.get('runner', {}).get('kind', 'python')
sentinel_on     = bool(cfg.get('sentinel', {}).get('enabled', False))
project_name    = cfg.get('project_name', os.path.basename(PROJECT_ROOT))
branch          = cfg.get('branch', '(unknown)')
loop_status     = state.get('status', 'unknown')
started_at      = state.get('started_at', '')
last_iter_at    = state.get('last_iter_at', '')
last_pid        = state.get('last_pid')

# Is the loop process alive?
pid_alive = False
if last_pid:
    try:
        os.kill(int(last_pid), 0)
        pid_alive = True
    except (OSError, ValueError):
        pid_alive = False

stop_file_present = os.path.exists(R + '/STOP')

# ---- Progress ----
completed = state.get('completed_tasks', 0)
total     = state.get('total_tasks', 0)
iters_run = state.get('total_iters_run', 0)

iter_dirs = sorted(glob.glob(R + '/iterations/iter-*'))

# Last iter outcome
last_iter_outcome = None
last_iter_task = None
if iter_dirs:
    last_marker_p = os.path.join(iter_dirs[-1], 'exit_marker.txt')
    if os.path.exists(last_marker_p):
        try:
            last_iter_outcome = open(last_marker_p).read().strip().splitlines()[0]
        except Exception:
            pass

# ---- Recent activity (last 5 iter outcomes from iter dirs) ----
recent_activity = []
for d in iter_dirs[-5:]:
    iter_name = os.path.basename(d)
    iter_n = int(re.sub(r'\D', '', iter_name) or 0)
    marker_p = os.path.join(d, 'exit_marker.txt')
    outcome = None
    if os.path.exists(marker_p):
        try:
            outcome = open(marker_p).read().strip().splitlines()[0]
        except Exception:
            pass
    # Try to extract the task this iter worked on
    task = None
    prompt_p = os.path.join(d, 'prompt.md')
    if os.path.exists(prompt_p):
        try:
            ptext = open(prompt_p).read()
            m = re.search(r'(?:^|\n)#+\s*The task\s*\n+([^\n]+)', ptext)
            if m: task = m.group(1).strip()
        except Exception:
            pass
    # Duration estimate
    duration_sec = None
    log_p = os.path.join(d, 'agent.log')
    if os.path.exists(prompt_p) and os.path.exists(log_p):
        try:
            dur = os.path.getmtime(log_p) - os.path.getmtime(prompt_p)
            if 0 <= dur < 86400:
                duration_sec = int(dur)
        except Exception:
            pass
    recent_activity.append({
        'iter': iter_n,
        'outcome': outcome,
        'task': task,
        'duration_sec': duration_sec,
    })

# ---- Questions raised (with oracle answers + sentinel verdicts) ----
questions_raised = []
seen_keys = set()
for f in sorted(glob.glob(R + '/questions/answered/*.md')):
    name = os.path.basename(f)
    try:
        content = open(f).read()
    except Exception:
        continue
    iter_n = None
    confidence = None
    sentinel_verdict = None
    asked_by = None
    fm = re.match(r'^---\n(.*?)\n---', content, re.S)
    if fm:
        for line in fm.group(1).splitlines():
            if line.startswith('iter:'):              iter_n = line.split(':',1)[1].strip()
            elif line.startswith('confidence:'):      confidence = line.split(':',1)[1].strip()
            elif line.startswith('sentinel_verdict:'):sentinel_verdict = line.split(':',1)[1].strip()
            elif line.startswith('answers_question:'):asked_by = line.split(':',1)[1].strip()
    dedupe_key = asked_by or name
    if dedupe_key in seen_keys:
        continue
    seen_keys.add(dedupe_key)
    # Extract original question text
    q_text = ''
    for pat in [r'^#+\s*Question\s*\n+(.+?)(?=\n#+|\Z)',
                r'^##?\s*Original question\s*\n+(.+?)(?=\n#+|\Z)',
                r'^##?\s*The question\s*\n+(.+?)(?=\n#+|\Z)']:
        m = re.search(pat, content, re.M | re.S)
        if m:
            q_text = m.group(1).strip()
            break
    if not q_text:
        after_fm = re.sub(r'^---\n.*?\n---\n?', '', content, count=1, flags=re.S)
        for para in after_fm.split('\n\n'):
            para = para.strip()
            if para and not para.startswith('#'):
                q_text = para
                break
    # Extract the answer body (after the frontmatter, after any "## Answer" heading)
    a_text = ''
    m = re.search(r'^##?\s*Answer\s*\n+(.+?)(?=\n##?\s|\Z)', content, re.M | re.S)
    if m:
        a_text = m.group(1).strip()
    else:
        after_fm = re.sub(r'^---\n.*?\n---\n?', '', content, count=1, flags=re.S)
        # Pick the last paragraph as answer if no explicit Answer heading
        paras = [p.strip() for p in after_fm.split('\n\n') if p.strip()]
        if paras: a_text = paras[-1]
    questions_raised.append({
        'id': name.removesuffix('.md'),
        'iter': iter_n,
        'question': q_text[:1000],
        'oracle_answer': a_text[:2000],
        'oracle_confidence': confidence,
        'sentinel_verdict': sentinel_verdict,
    })

# Pending questions (oracle hasn't gotten to them)
pending_questions = []
for f in sorted(glob.glob(R + '/questions/pending/*.md')):
    name = os.path.basename(f)
    try:
        content = open(f).read()
    except Exception:
        continue
    # First non-empty non-heading line as summary
    summary = ''
    for line in content.splitlines():
        line = line.strip()
        if line and not line.startswith('#') and not line.startswith('---'):
            summary = line
            break
    pending_questions.append({
        'id': name.removesuffix('.md'),
        'summary': summary[:200],
    })

# ---- Failed iters (with lesson if available) ----
failed_iters = []
for d in iter_dirs:
    iter_name = os.path.basename(d)
    iter_n = int(re.sub(r'\D', '', iter_name) or 0)
    marker_p = os.path.join(d, 'exit_marker.txt')
    if not os.path.exists(marker_p):
        continue
    try:
        marker = open(marker_p).read().strip().splitlines()[0]
    except Exception:
        continue
    if marker != 'RALPH_ITER_FAIL':
        continue
    task = None
    prompt_p = os.path.join(d, 'prompt.md')
    if os.path.exists(prompt_p):
        try:
            ptext = open(prompt_p).read()
            m = re.search(r'(?:^|\n)#+\s*The task\s*\n+([^\n]+)', ptext)
            if m: task = m.group(1).strip()
        except Exception:
            pass
    # Look up the matching lesson in guardrails.md (best effort: the last appended block)
    lesson = None
    gr = R + '/guardrails.md'
    if os.path.exists(gr):
        try:
            gtext = open(gr).read()
            # Convention: each lesson is a markdown block starting with `## Lesson` or
            # `### iter-NNN`. We grab the block referencing this iter if any.
            blocks = re.findall(r'(?:^|\n)#+\s+(?:iter[- ]?' + str(iter_n) + r'|Lesson[^\n]*' + str(iter_n) + r')\b.*?(?=\n#+ |\Z)', gtext, re.I | re.S)
            if blocks:
                lesson = blocks[-1].strip()[:1500]
        except Exception:
            pass
    failed_iters.append({
        'iter': iter_n,
        'task': task,
        'lesson': lesson,
    })

# ---- Hangs detected + smart-extension watchdog summary (PRD §7.5) ----
# An iter counts as a "hang" if its per-iter logs show the legacy hang text, a
# RALPH_HANG marker, or a denied `[hang-watchdog]` record. Each hang entry is
# enriched with elapsed_sec_at_kill / extensions_granted / kill_reason. Iters
# that received >=1 granted extension roll up into extensions_granted_summary —
# a field omitted entirely when no extension was ever granted, so pre-2026-05-22
# consumers see the exact same report shape they did before.
loop_cfg = cfg.get('loop') if isinstance(cfg.get('loop'), dict) else {}
HANG_TIMEOUT_SEC           = int(loop_cfg.get('hang_timeout_seconds') or 1800)
HANG_MAX_TOTAL_SEC         = int(loop_cfg.get('hang_max_total_seconds') or 5400)
HANG_PRODUCTIVE_WINDOW_SEC = int(loop_cfg.get('hang_productive_window_seconds') or 60)

# Granted: "[hang-watchdog] iter=13 extended limit=1800→3000 extensions_used=1/3 reason=productive growth=3247 bytes"
GRANTED_RE = re.compile(
    r'\[hang-watchdog\]\s+iter=\d+\s+extended\s+limit=\d+\D+?(\d+)\s+'
    r'extensions_used=\d+/\d+\s+reason=\S+\s+growth=\d+')
# Denied:  "[hang-watchdog] iter=13 NOT extended reason=productivity_check_failed growth=312 bytes"
DENIED_RE = re.compile(
    r'\[hang-watchdog\]\s+iter=\d+\s+NOT\s+extended\s+reason=(\S+)\s+growth=\d+')
LEGACY_HANG_RE = re.compile(
    r'idle timeout|total timeout|hang_detector|HANG_STALL_SEC|HANG_TIMEOUT_SEC')

hangs_detected = []
ext_summary = {'total_extensions_granted': 0, 'iters_with_extensions': []}

for d in iter_dirs:
    iter_name = os.path.basename(d)
    iter_n = int(re.sub(r'\D', '', iter_name) or 0)
    # Watchdog records land in the per-iter runner.log (PRD §7.5); legacy hang
    # text lands in agent.log. Scan whichever exist.
    blob = ''
    newest_log_mtime = None
    for fn in ('runner.log', 'agent.log'):
        p = os.path.join(d, fn)
        if not os.path.exists(p):
            continue
        try:
            blob += open(p, errors='ignore').read() + '\n'
            mt = os.path.getmtime(p)
            if newest_log_mtime is None or mt > newest_log_mtime:
                newest_log_mtime = mt
        except Exception:
            pass
    if not blob:
        continue

    marker = None
    marker_p = os.path.join(d, 'exit_marker.txt')
    if os.path.exists(marker_p):
        try:
            marker = open(marker_p).read().strip().splitlines()[0]
        except Exception:
            pass

    granted = [m for m in (GRANTED_RE.match(ln.strip()) for ln in blob.splitlines()) if m]
    denied  = [m for m in (DENIED_RE.match(ln.strip())  for ln in blob.splitlines()) if m]
    # The final extended budget = highest "limit→X" reached, or the soft ceiling.
    final_budget = max([int(m.group(1)) for m in granted], default=HANG_TIMEOUT_SEC)

    is_hang = bool(denied) or ('RALPH_HANG' in blob) or (marker == 'RALPH_HANG') \
        or bool(LEGACY_HANG_RE.search(blob))

    elapsed_sec_at_kill = None
    if is_hang:
        # A denied record names the exact reason; a legacy/RALPH_HANG with no
        # denial is the idle-stall detector firing mid-budget.
        kill_reason = denied[-1].group(1) if denied else 'idle_stall'
        if kill_reason == 'max_total_reached':
            elapsed_sec_at_kill = HANG_MAX_TOTAL_SEC
        elif kill_reason == 'productivity_check_failed':
            # Productivity is measured across one window past the soft ceiling.
            elapsed_sec_at_kill = final_budget + HANG_PRODUCTIVE_WINDOW_SEC
        else:  # idle_stall — killed mid-budget; the current budget is the estimate
            elapsed_sec_at_kill = final_budget
        excerpt = '\n'.join([ln for ln in blob.splitlines() if ln.strip()][-5:])
        killed_at = None
        if newest_log_mtime is not None:
            try:
                killed_at = datetime.datetime.fromtimestamp(
                    newest_log_mtime, datetime.timezone.utc).isoformat()
            except Exception:
                pass
        hangs_detected.append({
            'iter': iter_n,
            'killed_at': killed_at,
            'elapsed_sec_at_kill': elapsed_sec_at_kill,
            'extensions_granted': len(granted),
            'kill_reason': kill_reason,
            'last_pane_excerpt': excerpt,
        })

    if granted:
        if is_hang:
            final_runtime_sec = elapsed_sec_at_kill
        else:
            # A productive iter that finished within its extended budget: prefer
            # the real wall-clock (prompt.md -> newest-log mtime delta), fall back
            # to the final extended budget when timing data is unavailable.
            final_runtime_sec = final_budget
            prompt_p = os.path.join(d, 'prompt.md')
            if os.path.exists(prompt_p) and newest_log_mtime is not None:
                try:
                    dur = newest_log_mtime - os.path.getmtime(prompt_p)
                    if 0 <= dur < 86400:
                        final_runtime_sec = int(dur)
                except Exception:
                    pass
        ext_summary['total_extensions_granted'] += len(granted)
        ext_summary['iters_with_extensions'].append({
            'iter': iter_n,
            'extensions_granted': len(granted),
            'final_runtime_sec': final_runtime_sec,
            'outcome': marker,
        })

# ---- Sentinel reviews ----
sentinel_reviews = []
if sentinel_on:
    for d in iter_dirs:
        iter_name = os.path.basename(d)
        iter_n = int(re.sub(r'\D', '', iter_name) or 0)
        log_p = os.path.join(d, 'agent.log')
        if not os.path.exists(log_p):
            continue
        try:
            text = open(log_p, errors='ignore').read()
        except Exception:
            continue
        invs = len(re.findall(r'sentinel_review', text))
        if not invs:
            continue
        sentinel_reviews.append({
            'iter': iter_n,
            'invocations': invs,
            'critical': len(re.findall(r'\bcritical\b', text, re.I)),
            'warning':  len(re.findall(r'\bwarning\b', text, re.I)),
            'info':     len(re.findall(r'\binfo\b', text, re.I)),
            'silent_success': len(re.findall(r'silentSuccess', text)),
            'internal_error': len(re.findall(r'INTERNAL_ERROR', text)),
        })

# ---- Commits (last 20 on the branch) ----
commits = []
try:
    out = subprocess.run(
        ['git', '-C', PROJECT_ROOT, 'log', '--oneline', '--format=%H%x09%s%x09%cI', '-20', branch],
        capture_output=True, text=True, timeout=10,
    )
    if out.returncode == 0:
        for line in out.stdout.strip().splitlines():
            parts = line.split('\t', 2)
            if len(parts) == 3:
                commits.append({'sha': parts[0][:12], 'msg': parts[1], 'at': parts[2]})
except Exception:
    pass

# ---- Attention items ----
attention_items = []
if pending_questions:
    attention_items.append({
        'kind': 'pending_questions',
        'summary': f'{len(pending_questions)} unanswered question(s) — oracle has not reached these yet',
    })
if loop_status == 'blocked':
    attention_items.append({
        'kind': 'loop_blocked',
        'summary': 'Loop is BLOCKED — needs human intervention',
    })
if loop_status == 'running' and not pid_alive:
    attention_items.append({
        'kind': 'pid_dead',
        'summary': f"state.json says 'running' but pid {last_pid} is dead — loop probably crashed",
    })
if loop_status == 'waiting_on_quota':
    # NOT an error — the loop hit a quota/rate-limit block and is sleeping until
    # the quota window resets, then it auto-resumes the SAME task. No failure was
    # counted and nothing needs human action; this is purely informational.
    _qb_at = state.get('last_quota_block_at') or 'unknown time'
    attention_items.append({
        'kind': 'waiting_on_quota',
        'summary': f"⏳ Loop is WAITING ON QUOTA (rate-limit/session-limit hit at {_qb_at}). "
                   f"It is sleeping and will auto-resume the same task when quota returns — "
                   f"no failure counted, nothing to do.",
    })
if failed_iters:
    attention_items.append({
        'kind': 'failed_iters',
        'summary': f'{len(failed_iters)} failed iter(s) — check lessons in guardrails.md',
        'count': len(failed_iters),
    })
low_conf = [q for q in questions_raised if (q.get('oracle_confidence') or '').lower() in ('low', 'unknown')]
for q in low_conf:
    attention_items.append({
        'kind': 'low_confidence_oracle_answer',
        'iter': q.get('iter'),
        'summary': f'Oracle picked an answer with low confidence — review before merging',
        'question_id': q.get('id'),
    })

# ---- Final shape ----
out = {
    'loop_id': state.get('loop_id') or os.path.basename(PROJECT_ROOT),
    'header': {
        'project': project_name,
        'project_root': PROJECT_ROOT,
        'branch': branch,
        'runner_kind': runner_kind,
        'sentinel_enabled': sentinel_on,
        'started_at': started_at,
        'last_active_at': last_iter_at,
        'current_state': loop_status,
    },
    'progress': {
        'tasks_done': completed,
        'tasks_total': total,
        'iters_run': iters_run,
        'last_iter_outcome': last_iter_outcome,
    },
    'loop_status': {
        'pid_alive': pid_alive,
        'last_pid': last_pid,
        'stop_file_present': stop_file_present,
        'blocked_reason': state.get('blocked_reason'),
        'consecutive_failures': state.get('consecutive_failures', 0),
        'stop_requested': bool(state.get('stop_requested', False)),
        'questions_raised_total': state.get('questions_raised', 0),
    },
    'recent_activity': recent_activity,
    'questions_raised': questions_raised,
    'pending_questions': pending_questions,
    'failed_iters': failed_iters,
    'hangs_detected': hangs_detected,
    'sentinel_reviews': sentinel_reviews,
    'commits': commits,
    'attention_items': attention_items,
    'schema_version': 1,
}
# extensions_granted_summary is OMITTED entirely when no extension was granted
# (PRD §7.5 backwards-compat: pre-2026-05-22 reports never carried this key).
if ext_summary['total_extensions_granted'] > 0:
    out['extensions_granted_summary'] = ext_summary
print(json.dumps(out, indent=2))
PYEOF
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
HOLD_REASON=""; HOLD_NOTE=""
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
print(f\"HOLD_REASON='{esc(s.get('hold_reason', ''))}'\")
print(f\"HOLD_NOTE='{esc(s.get('hold_note', ''))}'\")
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
  awaiting_human)
    if [[ "$HOLD_REASON" == "claude_auth" ]]; then
      attn "Loop PAUSED — claude needs /login (auto-resumes once login restored)"
    else
      attn "Loop AWAITING HUMAN${HOLD_REASON:+ (${HOLD_REASON})}"
    fi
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

# Hangs detected + smart-extension watchdog rollup (PRD §7.5)
header "Hangs detected"
R="$R" python3 <<'PYEOF'
import os, re, glob
R = os.environ['R']
GRANTED_RE = re.compile(r'\[hang-watchdog\]\s+iter=\d+\s+extended\s+limit=\d+\D+?(\d+)\s+'
                        r'extensions_used=\d+/\d+\s+reason=\S+\s+growth=\d+')
DENIED_RE  = re.compile(r'\[hang-watchdog\]\s+iter=\d+\s+NOT\s+extended\s+reason=(\S+)\s+growth=\d+')
LEGACY_RE  = re.compile(r'idle timeout|total timeout|hang_detector|HANG_STALL_SEC|HANG_TIMEOUT_SEC')
hangs, ext_iters, total_ext = [], [], 0
for d in sorted(glob.glob(R + '/iterations/iter-*')):
    if not os.path.isdir(d):
        continue
    iter_n = int(re.sub(r'\D', '', os.path.basename(d)) or 0)
    blob = ''
    for fn in ('runner.log', 'agent.log'):
        p = os.path.join(d, fn)
        if os.path.exists(p):
            try:
                blob += open(p, errors='ignore').read() + '\n'
            except Exception:
                pass
    if not blob:
        continue
    marker = ''
    mp = os.path.join(d, 'exit_marker.txt')
    if os.path.exists(mp):
        try:
            marker = open(mp).read().strip().splitlines()[0]
        except Exception:
            pass
    granted = [m for m in (GRANTED_RE.match(l.strip()) for l in blob.splitlines()) if m]
    denied  = [m for m in (DENIED_RE.match(l.strip())  for l in blob.splitlines()) if m]
    is_hang = bool(denied) or 'RALPH_HANG' in blob or marker == 'RALPH_HANG' or bool(LEGACY_RE.search(blob))
    if is_hang:
        hangs.append((iter_n, denied[-1].group(1) if denied else 'idle_stall', len(granted)))
    if granted:
        total_ext += len(granted)
        ext_iters.append((iter_n, len(granted), marker or '?'))
if hangs:
    for it, kr, ng in hangs:
        print(f"  ⚠ iter-{it:03d} hung — kill_reason={kr}, extensions_granted={ng}")
else:
    print("  ✓ No hangs")
# A new "Extensions granted" section — only when the smart-watchdog granted >=1.
if total_ext > 0:
    print()
    print(f"━━━ Extensions granted ━━━")
    print(f"  Total smart-extensions granted this loop: {total_ext}")
    for it, ng, oc in ext_iters:
        print(f"  · iter-{it:03d}: {ng} extension(s) granted, outcome {oc}")
PYEOF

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
if [[ "$LOOP_STATUS" == "awaiting_human" ]]; then
  if [[ "$HOLD_REASON" == "claude_auth" ]]; then
    attn "Loop PAUSED on the claude login wall — fix: run 'claude' then '/login' (it auto-resumes once login is restored)"
  else
    attn "Loop is AWAITING_HUMAN${HOLD_REASON:+ (${HOLD_REASON})}${HOLD_NOTE:+: ${HOLD_NOTE}}"
  fi
  attn_items=$((attn_items+1))
fi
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
