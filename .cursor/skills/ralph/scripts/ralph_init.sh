#!/usr/bin/env bash
# ralph_init.sh — scaffold .ralph/ in a project from a PRD.
#
# Usage:
#   ralph_init.sh <prd-path> [--stack flutter|node|next|python|generic] [--project-root <path>]
#                            [--test-cmd "..."] [--lint-cmd "..."] [--build-cmd "..."]
#                            [--branch <name>]
#
# - <prd-path>: relative or absolute path to the PRD markdown file. Required.
# - If --stack omitted, auto-detects from the project root (pubspec.yaml → flutter, etc).
# - If --test-cmd/--lint-cmd omitted, picks sensible defaults based on stack.
# - Creates .ralph/ with config.json, prd.md (copied), tracker.md, guardrails.md, journal.md, state.json.
# - Extracts checkboxes from PRD into tracker.md. If PRD has none, writes a stub for the user to fill.
# - Creates and switches to branch ralph/<timestamp> (only if --branch not given AND current branch is main/master).
#
# Supervisor-compat flags (used by WSL ralph-supervisor systemd service):
#   --prd <path>            alias for the positional <prd-path>
#   --branch-suffix <s>     appends `-<s>` to the auto-generated ralph/<timestamp> branch
#   --model-override <m>    advisory; recorded in config.json.loop.model_override AND, when
#                           runner-kind is openhands-conversation, written to
#                           runner.openhands.profile_name (the user's worker LlmProfile name).
#   --oracle-model-override <m>  the user's ORACLE LlmProfile name. When runner-kind is
#                           openhands-conversation, resolved per PRD §4.2 (oracle setting →
#                           worker setting → active) and written to
#                           runner.openhands.oracle_profile_name. Blank ⇒ oracle reuses the
#                           worker profile (today's single-model behaviour).
#   --oracle-prime-model-override <m>  the user's ORACLE PRIME LlmProfile name. When
#                           runner-kind is openhands-conversation, resolved per PRD §4.5
#                           (prime → oracle → worker → active) and written to
#                           config.oracle_prime.profile_name. Blank ⇒ Prime reuses the
#                           resolved oracle profile (which itself falls back to worker).
#   --max-iter <N>          folds into config.json.loop.max_iter (caps the loop)
#   --runner-kind <kind>    one of: claude-tmux | python | openhands-conversation.
#                           Rewrites runner.kind in the generated config.json. When
#                           "openhands-conversation", the runner.openhands sub-block is
#                           activated (drives the loop through the user's per-user
#                           OpenHands conversation — any model, the user's MCP set,
#                           full JWT/sandbox isolation). See
#                           POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PRD_PATH=""
STACK=""
PROJECT_ROOT=""
TEST_CMD=""
LINT_CMD=""
BUILD_CMD=""
BRANCH=""
BRANCH_SUFFIX=""
MODEL_OVERRIDE=""
ORACLE_MODEL_OVERRIDE=""
ORACLE_PRIME_MODEL_OVERRIDE=""
MAX_ITER=""
RUNNER_KIND=""

usage() {
  sed -n '2,30p' "${BASH_SOURCE[0]}"
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --stack) STACK="$2"; shift 2 ;;
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --test-cmd) TEST_CMD="$2"; shift 2 ;;
    --lint-cmd) LINT_CMD="$2"; shift 2 ;;
    --build-cmd) BUILD_CMD="$2"; shift 2 ;;
    --branch) BRANCH="$2"; shift 2 ;;
    # Supervisor-compat aliases (see header comment) — accepted on both Mac
    # and WSL so the same script can serve the WSL ralph-supervisor and the
    # human-driven Mac CLI without divergence.
    --prd) PRD_PATH="$2"; shift 2 ;;
    --branch-suffix) BRANCH_SUFFIX="$2"; shift 2 ;;
    --model-override) MODEL_OVERRIDE="$2"; shift 2 ;;
    --oracle-model-override) ORACLE_MODEL_OVERRIDE="$2"; shift 2 ;;
    --oracle-prime-model-override) ORACLE_PRIME_MODEL_OVERRIDE="$2"; shift 2 ;;
    --max-iter) MAX_ITER="$2"; shift 2 ;;
    --runner-kind) RUNNER_KIND="$2"; shift 2 ;;
    -h|--help) usage ;;
    -*) die "Unknown flag: $1" ;;
    *) if [[ -z "$PRD_PATH" ]]; then PRD_PATH="$1"; shift; else die "Unexpected arg: $1"; fi ;;
  esac
done

# Validate --runner-kind early (before any filesystem mutation) so a typo fails fast.
if [[ -n "$RUNNER_KIND" ]]; then
  case "$RUNNER_KIND" in
    claude-tmux|python|openhands-conversation) : ;;
    *) die "Unknown --runner-kind '$RUNNER_KIND' (want: claude-tmux | python | openhands-conversation)" ;;
  esac
fi

# If no --runner-kind was passed, inherit from the existing .ralph/config.json
# (if it exists and is non-empty). This prevents queue auto-advance from silently
# downgrading to the template default (python) when init_args didn't carry the flag.
# The sniff happens BEFORE any filesystem mutation so git stash doesn't hide the file.
if [[ -z "$RUNNER_KIND" ]]; then
  _EXISTING_CFG="$PROJECT_ROOT/.ralph/config.json"
  if [[ -s "$_EXISTING_CFG" ]]; then
    _SNIFFED="$(python3 -c "
import json, sys
try:
    c = json.load(open(sys.argv[1]))
    k = c.get('runner', {}).get('kind', '')
    if k in ('claude-tmux', 'python', 'openhands-conversation'):
        print(k)
except Exception:
    pass
" "$_EXISTING_CFG" 2>/dev/null || true)"
    if [[ -n "$_SNIFFED" ]]; then
      RUNNER_KIND="$_SNIFFED"
      warn "No --runner-kind passed; inherited '$RUNNER_KIND' from existing .ralph/config.json"
    fi
  fi
fi

[[ -n "$PRD_PATH" ]] || die "PRD path is required. See --help."
[[ -f "$PRD_PATH" ]] || die "PRD not found: $PRD_PATH"

# Absolute PRD path so we can copy after cd'ing into the project root.
PRD_ABS="$(cd "$(dirname "$PRD_PATH")" && pwd)/$(basename "$PRD_PATH")"

# Copy PRD to a temp file IMMEDIATELY — git stash -u (below) would otherwise hide it
# from us when the PRD lives inside an untracked path of the project root.
PRD_TEMP="$(mktemp -t ralph-prd-XXXXXX).md"
cp "$PRD_ABS" "$PRD_TEMP"
trap 'rm -f "$PRD_TEMP"' EXIT

if [[ -z "$PROJECT_ROOT" ]]; then
  PROJECT_ROOT="$PWD"
fi
PROJECT_ROOT="$(cd "$PROJECT_ROOT" && pwd)"
cd "$PROJECT_ROOT"

PROJECT_NAME="$(basename "$PROJECT_ROOT")"

# --- Stack detection ---
if [[ -z "$STACK" ]]; then
  if [[ -f "pubspec.yaml" ]]; then STACK="flutter"
  elif [[ -f "next.config.js" || -f "next.config.mjs" || -f "next.config.ts" ]]; then STACK="next"
  elif [[ -f "package.json" ]]; then STACK="node"
  elif [[ -f "pyproject.toml" || -f "requirements.txt" ]]; then STACK="python"
  else STACK="generic"
  fi
fi

# --- Defaults per stack ---
case "$STACK" in
  flutter)
    [[ -z "$TEST_CMD" ]] && TEST_CMD="flutter test"
    [[ -z "$LINT_CMD" ]] && LINT_CMD="flutter analyze"
    [[ -z "$BUILD_CMD" ]] && BUILD_CMD="flutter build apk --debug"
    ;;
  next)
    if [[ -f "pnpm-lock.yaml" ]]; then
      [[ -z "$TEST_CMD" ]] && TEST_CMD="pnpm test --run --passWithNoTests"
      [[ -z "$LINT_CMD" ]] && LINT_CMD="pnpm lint"
      [[ -z "$BUILD_CMD" ]] && BUILD_CMD="pnpm build"
    else
      [[ -z "$TEST_CMD" ]] && TEST_CMD="npm test --silent --if-present"
      [[ -z "$LINT_CMD" ]] && LINT_CMD="npm run lint --if-present"
      [[ -z "$BUILD_CMD" ]] && BUILD_CMD="npm run build"
    fi
    ;;
  node)
    [[ -z "$TEST_CMD" ]] && TEST_CMD="npm test --silent --if-present"
    [[ -z "$LINT_CMD" ]] && LINT_CMD="npm run lint --if-present"
    [[ -z "$BUILD_CMD" ]] && BUILD_CMD="npm run build --if-present"
    ;;
  python)
    [[ -z "$TEST_CMD" ]] && TEST_CMD="pytest -q"
    [[ -z "$LINT_CMD" ]] && LINT_CMD="ruff check ."
    [[ -z "$BUILD_CMD" ]] && BUILD_CMD="python -m build || true"
    ;;
  generic)
    [[ -z "$TEST_CMD" ]] && TEST_CMD="echo 'no test cmd configured' && true"
    [[ -z "$LINT_CMD" ]] && LINT_CMD="echo 'no lint cmd configured' && true"
    [[ -z "$BUILD_CMD" ]] && BUILD_CMD=":"
    ;;
  *) die "Unknown stack: $STACK" ;;
esac

# --- Git checks ---
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  warn "Not a git repo at $PROJECT_ROOT — initializing one."
  git init -q
  git add -A
  git -c user.email=ralph@local -c user.name=ralph commit -q --allow-empty -m "ralph: initial empty commit" || true
fi

CURRENT_BRANCH="$(git branch --show-current 2>/dev/null || echo "")"
if [[ -z "$BRANCH" ]]; then
  # Auto-create a ralph branch.
  BRANCH="ralph/$(date +%Y%m%d-%H%M%S)"
  # Supervisor-compat: append --branch-suffix if provided (sanitised).
  if [[ -n "$BRANCH_SUFFIX" ]]; then
    SAFE_SUFFIX="$(printf '%s' "$BRANCH_SUFFIX" | sed 's|[^A-Za-z0-9._-]|-|g' | sed 's/--*/-/g' | sed 's/^-//;s/-$//')"
    if [[ -n "$SAFE_SUFFIX" ]]; then
      BRANCH="${BRANCH}-${SAFE_SUFFIX}"
    fi
  fi
fi

if [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
  # If working tree is dirty, stash first.
  if [[ -n "$(git status --porcelain)" ]]; then
    git stash push -u -m "ralph_init_stash_$(date +%s)" >/dev/null
    warn "Stashed local changes before creating ralph branch (run: git stash list)."
  fi
  # Create or switch.
  if git rev-parse --verify "$BRANCH" >/dev/null 2>&1; then
    git checkout "$BRANCH" -q
  else
    git checkout -b "$BRANCH" -q
  fi
fi

# --- .ralph dir ---
mkdir -p .ralph/iterations

# --- Copy PRD (from the temp file we made BEFORE the stash, since stash -u may have hidden the original) ---
cp "$PRD_TEMP" .ralph/prd.md

# --- Extract checkboxes for tracker ---
# IMPORTANT (2026-05-22 fix): markdown checkboxes can span multiple lines, e.g.
#
#   - [ ] Phase 1 edge function deployed to dev. Both old and new payload
#         shapes return 200 OK in smoke tests.
#
# A naive `grep '^- \[ \]'` would only capture the first line and silently
# truncate the continuation, which corrupts the tracker (the loop sees a
# misleading task description and can't satisfy the acceptance criteria).
#
# Python-based extractor: walks the PRD, captures each `- [ ]` block including
# subsequent indented continuation lines (4+ spaces or tabs) until the next
# blank line, header, or new list item. Output is one line per checkbox with
# continuation lines joined by space.
TRACKER_TASKS="$(python3 - .ralph/prd.md <<'PY'
import re, sys
path = sys.argv[1]
with open(path) as f:
    lines = f.read().splitlines()

# Match: leading whitespace, "- [ ]" or "- [x]", capture rest.
CHECKBOX_RE = re.compile(r'^(\s*)-\s*\[\s*\]\s*(.*)$')
CONT_INDENT_RE = re.compile(r'^(\s+)\S')  # indented continuation line
TASK_END_RE   = re.compile(r'^\s*-\s*\[|^\s*\#|^\s*$|^[A-Za-z]')

out = []
i = 0
while i < len(lines):
    m = CHECKBOX_RE.match(lines[i])
    if not m:
        i += 1
        continue
    base_indent = len(m.group(1))
    parts = [m.group(2).rstrip()]
    j = i + 1
    while j < len(lines):
        ln = lines[j]
        if not ln.strip():
            break  # blank line ends the item
        cm = re.match(r'^(\s+)(\S.*)$', ln)
        if not cm:
            break  # not indented = new top-level content
        cont_indent = len(cm.group(1))
        # Continuation must be MORE indented than the "- " marker
        if cont_indent <= base_indent + 1:
            break
        # Stop if this line starts a new checkbox or heading
        if re.match(r'^\s*-\s*\[|^\s*\#', ln):
            break
        parts.append(cm.group(2).rstrip())
        j += 1
    text = ' '.join(parts).strip()
    out.append(f"- [ ] {text}")
    i = j

print('\n'.join(out))
PY
)"
if [[ -z "$TRACKER_TASKS" ]]; then
  TRACKER_TASKS="- [ ] FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop."
  warn "PRD has no '- [ ]' checkboxes. Wrote a stub tracker. EDIT .ralph/tracker.md BEFORE running."
fi

# --- Render templates ---
CREATED_AT="$(timestamp)"

# Use python for template substitution to safely handle ANY character in the
# command strings — sed treats '&' as "the entire match", which silently corrupts
# commands containing '2>&1' (a real bug we hit in the trial run).
export PROJECT_NAME PROJECT_ROOT STACK BRANCH TEST_CMD LINT_CMD BUILD_CMD CREATED_AT
python3 - "$RALPH_TEMPLATES/config.json.tmpl" .ralph/config.json <<'PYEOF'
import sys, os
tmpl_path, out_path = sys.argv[1], sys.argv[2]
tmpl = open(tmpl_path).read()
for k in ("PROJECT_NAME","PROJECT_ROOT","STACK","BRANCH","TEST_CMD","LINT_CMD","BUILD_CMD","CREATED_AT"):
    tmpl = tmpl.replace("{{" + k + "}}", os.environ.get(k, ""))
open(out_path, "w").write(tmpl)
PYEOF

# Use python to safely inject multi-line TASKS into tracker.md to avoid sed escaping headaches.
export TRACKER_TASKS
python3 - "$RALPH_TEMPLATES/tracker.md.tmpl" .ralph/tracker.md <<'PYEOF'
import sys, os
tmpl_path, out_path = sys.argv[1], sys.argv[2]
tmpl = open(tmpl_path).read()
tasks = os.environ.get("TRACKER_TASKS", "")
open(out_path, "w").write(tmpl.replace("{{TASKS}}", tasks))
PYEOF

cp "$RALPH_TEMPLATES/guardrails.md.tmpl" .ralph/guardrails.md
cp "$RALPH_TEMPLATES/journal.md.tmpl" .ralph/journal.md

sed "s|{{CREATED_AT}}|${CREATED_AT}|g" "$RALPH_TEMPLATES/state.json.tmpl" > .ralph/state.json

# Set initial total_tasks in state.json
read -r unchecked checked <<<"$(count_tasks .ralph/tracker.md)"
total=$((unchecked + checked))
json_set .ralph/state.json "total_tasks" "$total"
json_set .ralph/state.json "completed_tasks" "$checked"

# Record the PRD this loop is running. Used by _loop_inner.sh's
# end-of-loop hook to mark the matching queue.json entry as
# `completed` BEFORE archive_and_advance.sh inspects the queue.
# This fixes the 2026-05-25 bug where archive_and_advance kept
# re-popping a just-completed PRD because nothing marked it done
# in queue.json. See AGENTS.md hard rule #5 lineage / the
# POCKETHANDS_FCM_SERVER_PLAN re-pop incident.
PRD_ABS_ESC="$(printf '%s' "$PRD_ABS" | sed 's/"/\\"/g')"
json_set .ralph/state.json "running_prd_path" "\"$PRD_ABS_ESC\""

# Supervisor-compat: fold --max-iter / --model-override / --runner-kind into config.json.
# Used by the WSL ralph-supervisor's start_loop; ignored if not supplied.
#
# --runner-kind rewrites runner.kind. When openhands-conversation, --model-override
# (the user's worker LlmProfile name) is ALSO written to runner.openhands.profile_name and
# --oracle-model-override is resolved per PRD §4.2 into runner.openhands.oracle_profile_name
# so the oracle arm can target a stronger model than the bulk worker iters. The template
# already carries the runner.openhands sub-block defaults (base_url / jwt_env / timeouts /
# oracle_conversation_id); we only need to flip the kind and stamp the profile names here.
if [[ -n "$MAX_ITER" || -n "$MODEL_OVERRIDE" || -n "$ORACLE_MODEL_OVERRIDE" || -n "$ORACLE_PRIME_MODEL_OVERRIDE" || -n "$RUNNER_KIND" ]]; then
  python3 - .ralph/config.json "$MAX_ITER" "$MODEL_OVERRIDE" "$RUNNER_KIND" "$ORACLE_MODEL_OVERRIDE" "$ORACLE_PRIME_MODEL_OVERRIDE" <<'PYEOF'
import json, sys
cfg_path, max_iter_s, model_override, runner_kind, oracle_override, oracle_prime_override = sys.argv[1:]
with open(cfg_path) as f:
    cfg = json.load(f)

loop_cfg = cfg.setdefault('loop', {})
if max_iter_s:
    try:
        loop_cfg['max_iter'] = int(max_iter_s)
    except ValueError:
        # silently skip a malformed value rather than fail init
        pass
if model_override:
    loop_cfg['model_override'] = model_override

if runner_kind:
    runner_cfg = cfg.setdefault('runner', {})
    runner_cfg['kind'] = runner_kind
    if runner_kind == 'openhands-conversation':
        oh = runner_cfg.setdefault('openhands', {})
        # The user's worker LlmProfile name (passed as --model-override). Empty/blank ⇒
        # leave whatever the template defaulted (""), and the server falls back to the
        # user's active profile (handled server-side).
        if model_override and model_override.strip():
            oh['profile_name'] = model_override.strip()
        # Oracle profile resolution (PRD §4.2): oracle setting → worker setting → active.
        # profile_name already encodes "worker if set, else '' (=active)", so the rule
        # collapses to: oracle override if set, else the resolved worker profile_name.
        worker_profile = (oh.get('profile_name') or '')
        if oracle_override and oracle_override.strip():
            oh['oracle_profile_name'] = oracle_override.strip()
        else:
            oh['oracle_profile_name'] = worker_profile
        # A fresh loop has no oracle conversation yet; preserve any template default.
        oh.setdefault('oracle_conversation_id', None)
        # Oracle Prime profile resolution (PRD §4.5): prime → oracle → worker → active.
        # oh['oracle_profile_name'] already encodes "oracle if set, else worker
        # (else '' = active)", so the chain collapses to: prime override if set,
        # else the already-resolved oracle profile. Stamped into the TOP-LEVEL
        # oracle_prime block (the in-iter + loop-level Prime tier reads it there).
        prime_cfg = cfg.setdefault('oracle_prime', {})
        if oracle_prime_override and oracle_prime_override.strip():
            prime_cfg['profile_name'] = oracle_prime_override.strip()
        else:
            prime_cfg['profile_name'] = oh.get('oracle_profile_name') or ''

with open(cfg_path, 'w') as f:
    json.dump(cfg, f, indent=2)
PYEOF
fi

# --- gitignore additions ---
GIT_IGNORE_ENTRIES=(
  ".ralph/iterations/"
  ".ralph/STOP"
  ".ralph/state.json"
)
touch .gitignore
for entry in "${GIT_IGNORE_ENTRIES[@]}"; do
  if ! grep -qxF "$entry" .gitignore 2>/dev/null; then
    echo "$entry" >> .gitignore
  fi
done

# --- Initial commit on the ralph branch ---
git add -A
git -c user.email=ralph@local -c user.name=ralph commit -q -m "ralph(init): scaffold .ralph for $PROJECT_NAME ($STACK, $total tasks)" || true

# --- Summary ---
say "Initialized .ralph in $PROJECT_ROOT"
say "  Stack:      $STACK"
say "  Branch:     $BRANCH"
say "  Tests:      $TEST_CMD"
say "  Lint:       $LINT_CMD"
[[ -n "$RUNNER_KIND" ]] && say "  Runner:     $RUNNER_KIND"
say "  Tasks:      $unchecked unchecked / $total total"
say ""
say "Next: review .ralph/tracker.md, then run:"
say "  bash $RALPH_SKILL_DIR/scripts/ralph_run.sh --project-root \"$PROJECT_ROOT\""
