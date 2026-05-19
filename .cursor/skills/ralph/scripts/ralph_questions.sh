#!/usr/bin/env bash
# ralph_questions.sh — review what Ralph asked itself overnight.
#
# Usage:
#   ralph_questions.sh [--project-root <path>] [--show N|all] [--pending|--resolved|--all]
#
# Default: list all Q&A pairs (resolved). With --show ID prints full Q + A side by side.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
SCOPE="all"   # all | pending | resolved
SHOW=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --show) SHOW="$2"; shift 2 ;;
    --pending) SCOPE="pending"; shift ;;
    --resolved) SCOPE="resolved"; shift ;;
    --all) SCOPE="all"; shift ;;
    -h|--help) sed -n '2,10p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die "Unknown flag: $1" ;;
  esac
done

PROJECT_ROOT="$(resolve_project_root "$PROJECT_ROOT")"
require_ralph_initialized "$PROJECT_ROOT"
cd "$PROJECT_ROOT"

QD=".ralph/questions"
mkdir -p "$QD/pending" "$QD/answered" "$QD/resolved"

show_one() {
  local q_basename="$1"
  local q_file_resolved="$QD/resolved/$q_basename"
  local q_file_pending="$QD/pending/$q_basename"
  local a_file="$QD/answered/$q_basename"
  local q_file=""
  [[ -f "$q_file_resolved" ]] && q_file="$q_file_resolved"
  [[ -z "$q_file" && -f "$q_file_pending" ]] && q_file="$q_file_pending"

  echo ""
  echo "=========================================================================="
  echo "  $q_basename"
  echo "=========================================================================="
  if [[ -n "$q_file" ]]; then
    echo "----- QUESTION ($q_file) -----"
    cat "$q_file"
  else
    echo "  (no question file found for $q_basename)"
  fi
  echo ""
  if [[ -f "$a_file" ]]; then
    echo "----- ANSWER ($a_file) -----"
    cat "$a_file"
  else
    echo "  (no answer yet — still pending)"
  fi
  echo ""
}

if [[ -n "$SHOW" ]]; then
  # --show can be a full basename or a partial match.
  matches=()
  for d in "$QD/pending" "$QD/resolved" "$QD/answered"; do
    while IFS= read -r f; do
      [[ -n "$f" ]] && matches+=("$(basename "$f")")
    done < <(find "$d" -maxdepth 1 -name "*${SHOW}*.md" 2>/dev/null)
  done
  # Dedupe.
  if [[ ${#matches[@]} -eq 0 ]]; then
    die "No question matches '$SHOW'"
  fi
  uniq_matches=$(printf '%s\n' "${matches[@]}" | sort -u)
  for m in $uniq_matches; do
    show_one "$m"
  done
  exit 0
fi

# Listing mode.
echo "============================ Ralph Q&A Log ============================"
echo "Project: $(json_get .ralph/config.json project_name)"
echo "Questions raised total: $(json_get .ralph/state.json questions_raised)"
echo ""

print_list() {
  local label="$1"
  local dir="$2"
  local count
  count=$(find "$dir" -maxdepth 1 -name "Q-*.md" 2>/dev/null | wc -l | tr -d ' ')
  echo "[$label]  ($count)"
  if (( count == 0 )); then
    echo "  (none)"
    return
  fi
  for f in "$dir"/Q-*.md; do
    [[ -f "$f" ]] || continue
    local base; base=$(basename "$f")
    local first_q
    first_q=$(awk '/^# Question/{flag=1; next} flag && NF{print; exit}' "$f")
    local answer_marker=""
    if [[ -f "$QD/answered/$base" ]]; then
      local decision
      decision=$(awk '/^# Decision/{flag=1; next} flag && NF{print; exit}' "$QD/answered/$base")
      answer_marker="  → ${decision:0:80}"
    fi
    printf "  %s\n     Q: %s\n%s\n" "$base" "${first_q:0:90}" "${answer_marker}"
  done
  echo ""
}

case "$SCOPE" in
  pending)  print_list "PENDING (no answer yet)" "$QD/pending" ;;
  resolved) print_list "RESOLVED (answered)" "$QD/resolved" ;;
  all)
    print_list "PENDING (no answer yet)" "$QD/pending"
    print_list "RESOLVED (answered)" "$QD/resolved"
    ;;
esac

echo "To see the full Q+A for one item:"
echo "  bash $SCRIPT_DIR/ralph_questions.sh --project-root \"$PROJECT_ROOT\" --show <basename-or-substring>"
