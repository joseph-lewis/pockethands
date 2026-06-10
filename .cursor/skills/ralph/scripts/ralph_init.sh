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
PRIME_MODEL_OVERRIDE=""
# PER_ROLE_CASCADE Phase 2 — comma-separated ordered WORKER fallback profile
# names (the cascade tail the worker falls through to after its primary fails).
# Stamped into runner.openhands.fallback_profiles. Empty ⇒ no extra fallbacks.
WORKER_FALLBACK_PROFILES=""
MAX_ITER=""
RUNNER_KIND=""
# Worktree isolation: when on, the loop runs in its own git worktree dir on its
# own branch, leaving the user's main checkout untouched. Default off (env
# RALPH_WORKTREE=1 also enables). See _worktree.sh.
# DEFAULT ON (2026-06-07): worktree isolation is now the BAKED-IN default so a
# loop NEVER hijacks the user's current checkout / branch. Opt out explicitly
# with --no-worktree or RALPH_WORKTREE=0. If the project isn't a git repo with a
# commit, we auto-fall-back to an in-place loop (with a loud warning) below.
WORKTREE="${RALPH_WORKTREE:-1}"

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
    --oracle-prime-model-override) PRIME_MODEL_OVERRIDE="$2"; shift 2 ;;
    --worker-fallback-profiles) WORKER_FALLBACK_PROFILES="$2"; shift 2 ;;
    --max-iter) MAX_ITER="$2"; shift 2 ;;
    --runner-kind) RUNNER_KIND="$2"; shift 2 ;;
    --worktree) WORKTREE=1; shift ;;
    --no-worktree) WORKTREE=0; shift ;;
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

# --- Archive-before-clobber guard (2026-06-04 fix) ------------------------
# ROOT CAUSE this fixes: when a NEW PRD is started by re-running ralph_init.sh
# directly (i.e. the queue is BYPASSED — a human/agent runs init instead of
# letting archive_and_advance.sh advance the queue), the existing `.ralph/` of
# the PREVIOUS loop is silently overwritten below (mkdir + template render).
# If that previous loop had already COMPLETED its PRD but was killed before
# archive_and_advance.sh ran (so its queue entry was never flipped active->
# completed), its entry stays "active" FOREVER — stranded cruft that pollutes
# the queue and (in the worst case) is a re-run landmine. This is exactly how
# POCKETHANDS_RALPH_ORACLE_PRIME_PRD got stuck "active" on every branch.
#
# Fix: BEFORE we clobber `.ralph/`, snapshot the previous loop's identity and,
# if its work shipped (all tracker boxes ticked) but it was never archived,
# (a) archive the old `.ralph/` to `.ralph-<slug>/` and (b) mark its queue.json
# entry status=completed (with provenance) so it can never strand as "active".
# Captured here — BEFORE the branch switch/stash below touches the working tree.
PREV_RALPH_PRD=""
PREV_RALPH_DONE="no"
if [[ -f ".ralph/state.json" && -f ".ralph/tracker.md" ]]; then
  PREV_RALPH_PRD="$(python3 -c "import json;print(json.load(open('.ralph/state.json')).get('running_prd_path','') or '')" 2>/dev/null || echo "")"
  # "Done" = tracker has at least one task and zero unchecked boxes.
  PREV_RALPH_DONE="$(python3 -c "
import re,sys
t=open('.ralph/tracker.md').read()
checked=len(re.findall(r'^\s*-\s*\[x\]', t, re.M|re.I))
unchecked=len(re.findall(r'^\s*-\s*\[ \]', t, re.M))
print('yes' if (checked>0 and unchecked==0) else 'no')
" 2>/dev/null || echo "no")"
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

# ============================================================================
# ARCHIVE-LOSS ROOT-CAUSE FIX (2026-06-04)
# ----------------------------------------------------------------------------
# The `git stash push -u` below stages+cleans ALL untracked files. Archived
# loop dirs (.ralph-<slug>/ , .homer-<slug>/) are untracked, so unless they are
# git-IGNORED, `git stash -u`'s internal `git clean` DELETES their top-level
# files (state.json, queue.json, config.json, prd.md) — silently destroying the
# queue carry-over. This is THE bug that dropped queued PRDs at every phase
# boundary (observed 3×: Phase1→2, 2→3, 3→4 on COC_Player).
#
# The 2026-05-26 rescue-tarball defense SAVED the metadata but never PREVENTED
# the deletion, and the promised "refuse if .gitignore doesn't ignore .ralph-*"
# guard was never actually implemented. Fix it at the source: ensure the ignore
# patterns are written to .gitignore BEFORE the stash runs (not after, as the
# old code did at the bottom of this script — far too late).
#
# We write the FULL ignore set here (idempotent) so the archive dirs are
# protected before ANY git mutation. The bottom-of-script block is now a no-op
# re-assertion (kept for the non-branch-switch path).
# ============================================================================
ensure_ralph_gitignore() {
  # $PFX is "ralph" or "homer" (unified loop). Ignore BOTH the live dir and
  # every archive/clobber variant so git stash/clean can never reap them.
  local _entries=(
    ".ralph/" ".ralph-*" ".ralph.*"
    ".homer/" ".homer-*" ".homer.*"
    ".ralph/iterations/" ".ralph/STOP" ".ralph/state.json"
  )
  touch .gitignore
  local _added=0 _e
  for _e in "${_entries[@]}"; do
    if ! grep -qxF "$_e" .gitignore 2>/dev/null; then
      echo "$_e" >> .gitignore
      _added=$((_added + 1))
    fi
  done
  if (( _added > 0 )); then
    warn "gitignore: added $_added ralph/homer ignore pattern(s) (archive-loss guard)."
  fi
}
ensure_ralph_gitignore

# ============================================================================
# WORKTREE ISOLATION (2026-06-07)
# ----------------------------------------------------------------------------
# When --worktree (or RALPH_WORKTREE=1) is set, do NOT switch the user's main
# checkout onto the ralph branch. Instead create a dedicated git worktree for
# $BRANCH in a sibling dir and re-point PROJECT_ROOT at it. Everything below
# (and all of ralph_run.sh / _loop_inner.sh) then operates inside that worktree
# — a full checkout already on $BRANCH with a clean tree — so the user's main
# checkout (and whatever branch they have open in Cursor) is never touched.
#
# The stash/checkout block immediately below becomes a no-op inside the fresh
# worktree (CURRENT_BRANCH already == BRANCH), so we keep it for the non-
# worktree path without special-casing.
#
# AUTO-FALLBACK: worktrees require git + at least one commit. If this project
# can't support that, downgrade to an in-place loop with a LOUD warning rather
# than hard-failing — this is what makes "ON by default" safe everywhere.
if [[ "${WORKTREE:-0}" == "1" ]] && type wt_is_git_repo >/dev/null 2>&1 \
   && ! wt_is_git_repo "$PROJECT_ROOT"; then
  warn "Worktree isolation is the default, but '$PROJECT_ROOT' is not a git repo with a commit."
  warn "  -> Falling back to an IN-PLACE loop (it will use/own the current checkout)."
  warn "  -> To isolate: 'git init && git add -A && git commit -m init' first, or pass --no-worktree to silence this."
  WORKTREE=0
fi
if [[ "${WORKTREE:-0}" == "1" ]] && type wt_ensure >/dev/null 2>&1; then
  _origin_repo="$(wt_resolve_origin_repo "$PROJECT_ROOT")"
  say "Worktree mode: creating isolated worktree for branch '$BRANCH' (your main checkout stays put)."
  _wt_path="$(wt_ensure "$_origin_repo" "$BRANCH")" \
    || die "Failed to create git worktree for '$BRANCH'. Is '$_origin_repo' a git repo with at least one commit?"
  if [[ -z "$_wt_path" || ! -d "$_wt_path" ]]; then
    die "Worktree creation returned no path for '$BRANCH'."
  fi
  PROJECT_ROOT="$(cd "$_wt_path" && pwd)"
  cd "$PROJECT_ROOT"
  CURRENT_BRANCH="$(git branch --show-current 2>/dev/null || echo "")"
  # Re-assert the ignore set inside the worktree (its index is independent).
  ensure_ralph_gitignore
  say "  Worktree: $PROJECT_ROOT  (branch $CURRENT_BRANCH)"
elif [[ "${WORKTREE:-0}" == "1" ]]; then
  warn "Worktree mode requested but wt_ensure helper unavailable (old install). Falling back to in-place branch switch."
fi

if [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
  # If working tree is dirty, stash first.
  if [[ -n "$(git status --porcelain)" ]]; then
    # Belt-and-braces: even with the gitignore guard above, explicitly exclude
    # archive dirs from the stash via pathspec so a stale git index / odd CWD
    # can never let `git clean` reap them. The `:(exclude)` magic pathspec is
    # supported by git stash push since 2.13 (2017); harmless if no match.
    if ! git stash push -u -m "ralph_init_stash_$(date +%s)" \
          -- ':(exclude).ralph-*' ':(exclude).homer-*' ':(exclude).ralph.*' ':(exclude).homer.*' \
          >/dev/null 2>&1; then
      # Fallback for very old git that rejects exclude pathspec on stash.
      git stash push -u -m "ralph_init_stash_$(date +%s)" >/dev/null 2>&1 || true
    fi
    warn "Stashed local changes before creating ralph branch (run: git stash list)."
  fi
  # Create or switch.
  if git rev-parse --verify "$BRANCH" >/dev/null 2>&1; then
    git checkout "$BRANCH" -q
  else
    git checkout -b "$BRANCH" -q
  fi
fi

# --- Archive-before-clobber guard: act on the snapshot taken above ---------
# If the previous loop SHIPPED its PRD (all boxes ticked) but is about to be
# silently overwritten by this init, archive it + flip its queue entry to
# completed so it never strands as "active". Only fires on a queue-BYPASS init
# (the normal archive_and_advance path already handles archiving); here it's a
# safety net for the manual/direct-init case. Skips if the previous PRD is the
# SAME one we're (re)initialising (that's a deliberate re-init, not a clobber).
if [[ "$PREV_RALPH_DONE" == "yes" && -n "$PREV_RALPH_PRD" && -d ".ralph" && "$PREV_RALPH_PRD" != "$PRD_ABS" ]]; then
  _prev_slug="$(printf '%s' "$(basename "$PREV_RALPH_PRD" .md)" | tr '[:upper:]' '[:lower:]' | sed 's|[^a-z0-9]|-|g' | sed 's/--*/-/g' | cut -c1-60)"
  _prev_archive=".ralph-${_prev_slug}-clobber-$(date +%Y%m%d-%H%M%S)"
  warn "Archive-before-clobber: previous loop ($(basename "$PREV_RALPH_PRD")) shipped all tasks but was never archived."
  # (a) Flip the matching queue.json entry active/pending -> completed (with
  #     provenance) BEFORE we move .ralph aside, so the carried-forward queue
  #     (queue.json is git-tracked → survives the branch switch) is correct.
  if [[ -f ".ralph/queue.json" ]]; then
    python3 - "$PREV_RALPH_PRD" <<'PYEOF' || warn "  (queue self-heal skipped — non-fatal)"
import json,sys,datetime
prd=sys.argv[1]
p=".ralph/queue.json"
try:
    d=json.load(open(p))
except Exception:
    sys.exit(0)
changed=False
for e in d.get("entries",[]):
    if e.get("prd_path")==prd and e.get("status") in ("active","pending"):
        e["status"]="completed"
        e["completed_at"]=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        e["completed_by"]="ralph_init-archive-before-clobber"
        e["completion_note"]="Auto-healed: previous loop shipped all tracker tasks but was killed before archive_and_advance ran; flagged completed by ralph_init clobber-guard to prevent stranding as 'active'."
        changed=True
if changed:
    json.dump(d,open(p,"w"),indent=2)
    print("  queue entry self-healed -> completed:", prd, file=sys.stderr)
PYEOF
  fi
  # (b) Archive the old .ralph/ so its journal/tracker/logs are preserved.
  if cp -a ".ralph" "$_prev_archive" 2>/dev/null; then
    say "  Archived previous completed loop -> $_prev_archive"
  else
    warn "  (archive copy failed — non-fatal; proceeding)"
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

# Record the baseline commit (loop start) so the post-loop verification gate
# (_verify_complete.sh) can diff HEAD..start_commit to show the oracle exactly
# what this loop changed. Best-effort; verifier has fallbacks if absent.
_START_COMMIT="$(git rev-parse HEAD 2>/dev/null || true)"
[[ -n "$_START_COMMIT" ]] && json_set .ralph/state.json "start_commit" "\"$_START_COMMIT\""

# Record worktree provenance so ralph_run.sh (and status/stop) can locate this
# loop's isolated checkout, and so a human can find/clean it up later. In non-
# worktree mode these are written as the project root itself (a no-op marker).
if [[ "${WORKTREE:-0}" == "1" ]]; then
  _origin_for_cfg="$(wt_resolve_origin_repo "$PROJECT_ROOT")"
  _main_for_cfg="$(wt_main_worktree_root "$_origin_for_cfg")"
  PROJECT_ROOT_ESC="$(printf '%s' "$PROJECT_ROOT" | sed 's/"/\\"/g')"
  MAIN_ESC="$(printf '%s' "$_main_for_cfg" | sed 's/"/\\"/g')"
  json_set .ralph/config.json "loop.worktree_enabled" "true"
  json_set .ralph/config.json "loop.worktree_path" "\"$PROJECT_ROOT_ESC\""
  json_set .ralph/config.json "loop.origin_repo" "\"$MAIN_ESC\""
fi

# Supervisor-compat: fold --max-iter / --model-override / --runner-kind into config.json.
# Used by the WSL ralph-supervisor's start_loop; ignored if not supplied.
#
# --runner-kind rewrites runner.kind. When openhands-conversation, --model-override
# (the user's worker LlmProfile name) is ALSO written to runner.openhands.profile_name and
# --oracle-model-override is resolved per PRD §4.2 into runner.openhands.oracle_profile_name
# so the oracle arm can target a stronger model than the bulk worker iters. The template
# already carries the runner.openhands sub-block defaults (base_url / jwt_env / timeouts /
# oracle_conversation_id); we only need to flip the kind and stamp the profile names here.
if [[ -n "$MAX_ITER" || -n "$MODEL_OVERRIDE" || -n "$ORACLE_MODEL_OVERRIDE" || -n "$PRIME_MODEL_OVERRIDE" || -n "$RUNNER_KIND" || -n "$WORKER_FALLBACK_PROFILES" ]]; then
  python3 - .ralph/config.json "$MAX_ITER" "$MODEL_OVERRIDE" "$RUNNER_KIND" "$ORACLE_MODEL_OVERRIDE" "$PRIME_MODEL_OVERRIDE" "$WORKER_FALLBACK_PROFILES" <<'PYEOF'
import json, sys
cfg_path, max_iter_s, model_override, runner_kind, oracle_override, prime_override, worker_fallbacks_csv = sys.argv[1:]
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

# PER_ROLE_CASCADE Phase 2 — stamp the WORKER fallback cascade into
# runner.openhands.fallback_profiles (an ordered, de-duplicated JSON array of
# profile NAMEs). The OH runner falls through these in order when the primary
# worker profile errors / can't tool-call. Empty CSV ⇒ leave whatever the
# template had (default []). Stamp whenever the (resolved) runner is
# openhands-conversation, even if --runner-kind wasn't re-passed this init.
_eff_kind = (cfg.get('runner', {}) or {}).get('kind', runner_kind or '')
if (worker_fallbacks_csv or '').strip() and _eff_kind == 'openhands-conversation':
    _seen = set()
    _fallbacks = []
    for _name in worker_fallbacks_csv.split(','):
        _n = _name.strip()
        if _n and _n not in _seen:
            _seen.add(_n)
            _fallbacks.append(_n)
    oh2 = cfg.setdefault('runner', {}).setdefault('openhands', {})
    oh2['fallback_profiles'] = _fallbacks

# Oracle Prime profile (PRD §4.5 resolution: prime -> oracle -> worker -> active).
# Stamped into the TOP-LEVEL oracle_prime.profile_name (runner-agnostic — the
# loop-level Prime rescue AND the verify_reopen->Prime path both read this), the
# same way oracle_profile_name is stamped, so the supervisor's
# --oracle-prime-model-override reaches the loop instead of being silently
# dropped. Resolution chain (highest precedence first):
#     prime override  ->  oracle override  ->  worker override  ->  active ("")
# An empty resolved value means "inherit the user's active profile" (server-side).
# Only stamp when the runner is model-controlled (openhands-conversation/python)
# OR an explicit prime override was passed; for plain claude-tmux loops the loop
# can't swap Claude's model mid-flight so we leave the template default untouched.
if runner_kind in ('openhands-conversation', 'python') or (prime_override and prime_override.strip()):
    _prime = (prime_override or '').strip()
    _oracle = (oracle_override or '').strip()
    _worker = (model_override or '').strip()
    resolved_prime = _prime or _oracle or _worker  # else "" = active
    op = cfg.setdefault('oracle_prime', {})
    op['profile_name'] = resolved_prime

with open(cfg_path, 'w') as f:
    json.dump(cfg, f, indent=2)
PYEOF
fi

# --- gitignore additions ---
# Re-assert the full ignore set (idempotent). The critical write already
# happened BEFORE the stash above (ensure_ralph_gitignore) — this covers the
# code path where CURRENT_BRANCH == BRANCH (no stash) and documents intent.
# Includes .ralph-* / .homer-* archive patterns (the archive-loss root-cause fix).
ensure_ralph_gitignore

# --- Initial commit on the ralph branch ---
git add -A
git -c user.email=ralph@local -c user.name=ralph commit -q -m "ralph(init): scaffold .ralph for $PROJECT_NAME ($STACK, $total tasks)" || true

# --- Summary ---
say "Initialized .ralph in $PROJECT_ROOT"
say "  Stack:      $STACK"
say "  Branch:     $BRANCH"
if [[ "${WORKTREE:-0}" == "1" ]]; then
  say "  Worktree:   $PROJECT_ROOT  (isolated — your main checkout is untouched)"
fi
say "  Tests:      $TEST_CMD"
say "  Lint:       $LINT_CMD"
[[ -n "$RUNNER_KIND" ]] && say "  Runner:     $RUNNER_KIND"
say "  Tasks:      $unchecked unchecked / $total total"
say ""
say "Next: review .ralph/tracker.md, then run:"
say "  bash $RALPH_SKILL_DIR/scripts/ralph_run.sh --project-root \"$PROJECT_ROOT\""
