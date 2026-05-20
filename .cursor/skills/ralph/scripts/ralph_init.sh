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

usage() {
  sed -n '2,15p' "${BASH_SOURCE[0]}"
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
    -h|--help) usage ;;
    -*) die "Unknown flag: $1" ;;
    *) if [[ -z "$PRD_PATH" ]]; then PRD_PATH="$1"; shift; else die "Unexpected arg: $1"; fi ;;
  esac
done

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
TRACKER_TASKS="$(grep -nE '^\s*-\s*\[\s*\]' .ralph/prd.md | sed 's/^[0-9]*://' || true)"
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
say "  Tasks:      $unchecked unchecked / $total total"
say ""
say "Next: review .ralph/tracker.md, then run:"
say "  bash $RALPH_SKILL_DIR/scripts/ralph_run.sh --project-root \"$PROJECT_ROOT\""
