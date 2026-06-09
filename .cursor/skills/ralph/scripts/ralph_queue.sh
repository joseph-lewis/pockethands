#!/usr/bin/env bash
# ralph_queue.sh — manage the per-project Ralph queue.
#
# The queue is a JSON file at <project>/.ralph/queue.json with the shape:
#   {
#     "version": 1,
#     "entries": [
#       { "id": "q-<ts>", "prd_path": "...", "added_at": "...", "status": "pending", "init_args": [...] },
#       ...
#     ]
#   }
#
# When the active Ralph loop finishes cleanly (status=completed/finished), _loop_inner.sh
# archives the current .ralph/ → .ralph-<slug>/, then pops the next entry and runs
# `ralph_init.sh <prd_path>` followed by `ralph_run.sh --project-root <root> --unlimited`.
#
# If the loop ends with status in {paused_max_failures, awaiting_human, killed}, the queue
# is NOT advanced — the user must resolve the halt first.
#
# Usage:
#   ralph_queue.sh add    <prd-path> [--project-root P] [--init-arg ...]
#   ralph_queue.sh list   [--project-root P]
#   ralph_queue.sh remove <position-or-id> [--project-root P]
#   ralph_queue.sh peek   [--project-root P]   # used internally by _loop_inner.sh
#   ralph_queue.sh pop    [--project-root P]   # used internally by _loop_inner.sh
#   ralph_queue.sh clear  [--project-root P]
#
# Positions are 1-based ("1" = next to run).

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Worktree helpers (wt_*) for --branch-targeted queues. Sourced defensively.
[[ -f "$SCRIPT_DIR/_worktree.sh" ]] && source "$SCRIPT_DIR/_worktree.sh"

CMD=""
PROJECT_ROOT=""
WT_BRANCH=""
ARGS=()

if [[ $# -eq 0 ]]; then
  echo "Usage: ralph_queue.sh {add|list|remove|peek|pop|clear} [args...]" >&2
  exit 2
fi

CMD="$1"; shift

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    # --branch <ralph/...>: target a SPECIFIC worktree's queue by its branch.
    # With worktrees, each loop has its own .ralph/queue.json inside its worktree
    # dir — i.e. each branch IS a named queue. This lets you address one from
    # anywhere (e.g. queue more PRDs onto the "featureA" loop while "featureB"
    # runs independently). Alias --queue for the mental model "named queue".
    --branch|--queue) WT_BRANCH="$2"; shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

# --branch resolution: map a worktree branch -> its worktree dir (which holds
# that queue's .ralph). Takes precedence over PWD-walk and --project-root.
if [[ -n "$WT_BRANCH" ]] && type wt_ensure >/dev/null 2>&1; then
  _origin="$(wt_resolve_origin_repo "${PROJECT_ROOT:-$PWD}")"
  _wt="$(wt_ensure "$_origin" "$WT_BRANCH" 2>/dev/null || true)"
  if [[ -n "$_wt" && -d "$_wt/.ralph" ]]; then
    PROJECT_ROOT="$_wt"
  else
    echo "[queue] no worktree with .ralph for branch '$WT_BRANCH' (run ralph_init.sh --worktree --branch $WT_BRANCH first)" >&2
    exit 1
  fi
fi

# Resolve project root if not given.
if [[ -z "$PROJECT_ROOT" ]]; then
  d="$PWD"
  while [[ "$d" != "/" && -n "$d" ]]; do
    [[ -d "$d/.ralph" ]] && PROJECT_ROOT="$d" && break
    d="$(dirname "$d")"
  done
fi

# The `queues` command lists EVERY worktree's queue for a project, so it operates
# on the origin repo and does NOT require the main checkout to contain .ralph
# (with worktrees, .ralph lives in the worktrees, not the main repo). For all
# other commands we still require an initialized .ralph at the resolved root.
if [[ "$CMD" != "queues" ]]; then
  if [[ -z "$PROJECT_ROOT" || ! -d "$PROJECT_ROOT/.ralph" ]]; then
    echo "[queue] no .ralph/ in \$PWD or ancestors; pass --project-root <path>" >&2
    exit 1
  fi
else
  # For `queues`, fall back to the git repo root / PWD if no --project-root given.
  if [[ -z "$PROJECT_ROOT" ]]; then
    PROJECT_ROOT="$( (git rev-parse --show-toplevel 2>/dev/null) || echo "$PWD" )"
  fi
fi

QUEUE_FILE="$PROJECT_ROOT/.ralph/queue.json"

# Initialise queue.json if missing.
ensure_queue() {
  if [[ ! -f "$QUEUE_FILE" ]]; then
    cat > "$QUEUE_FILE" <<'EOF'
{
  "version": 1,
  "entries": []
}
EOF
  fi
}

# Generate a stable-ish id: q-<unix-ts>-<basename-of-prd-no-ext>
gen_id() {
  local prd="$1" base
  base="$(basename "$prd" .md)"
  echo "q-$(date +%s)-${base}"
}

case "$CMD" in
  add)
    if [[ ${#ARGS[@]} -lt 1 ]]; then
      echo "Usage: ralph_queue.sh add <prd-path> [extra init args...]" >&2
      exit 2
    fi
    PRD_PATH="${ARGS[0]}"
    # Normalize PRD to absolute path
    if [[ "$PRD_PATH" != /* ]]; then
      PRD_PATH="$(cd "$PWD" && cd "$(dirname "$PRD_PATH")" 2>/dev/null && pwd)/$(basename "$PRD_PATH")"
    fi
    if [[ ! -f "$PRD_PATH" ]]; then
      echo "[queue] PRD file not found: $PRD_PATH" >&2
      exit 1
    fi

    # ----------------------------------------------------------------------
    # DEPENDENT-PRD BRANCH INHERITANCE (auto, do-not-rely-on-the-caller).
    #
    # A queued PRD is run by archive_and_advance.sh IN-PLACE on the SAME
    # worktree + SAME branch as the loop it was queued behind. That means a
    # queued PRD automatically inherits every commit the previous PRD made —
    # but ONLY if the PRD file itself lives, COMMITTED, on that branch. If the
    # PRD file is authored on some OTHER branch's checkout (e.g. you wrote it
    # in the main repo dir which is on a different branch), the queue would
    # point at a path that resolves to the wrong branch — and `*_init.sh`'s
    # `git stash -u` can even hide an untracked PRD. Historically this was left
    # to the caller ("remember to commit the PRD on the loop's branch"), which
    # is a footgun.
    #
    # We now make it AUTOMATIC: if the PRD is not already a committed, tracked
    # file inside $PROJECT_ROOT (the loop's worktree), we import it there and
    # commit it onto the loop's branch, then queue the worktree-local path.
    # This guarantees inheritance regardless of where the caller authored it.
    # Opt out with QUEUE_NO_AUTOCOMMIT=1 (then we only warn, legacy behavior).
    # ----------------------------------------------------------------------
    _pr_real="$(cd "$PROJECT_ROOT" 2>/dev/null && pwd)"
    _is_git_wt=0
    if [[ -n "$_pr_real" ]] && git -C "$_pr_real" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      _is_git_wt=1
    fi

    _prd_inside=0
    case "$PRD_PATH" in
      "$_pr_real"/*) _prd_inside=1 ;;
    esac

    if [[ "${QUEUE_NO_AUTOCOMMIT:-0}" == "1" || "$_is_git_wt" != "1" ]]; then
      # Legacy / non-git: just warn if outside, don't touch anything.
      [[ "$_prd_inside" == "1" ]] || echo "[queue] WARNING: PRD is outside project root and auto-import is off/non-git. Continuing anyway." >&2
    else
      _branch="$(git -C "$_pr_real" branch --show-current 2>/dev/null || echo '?')"
      _dest_rel="prds/$(basename "$PRD_PATH")"
      _dest_abs="$_pr_real/$_dest_rel"

      if [[ "$_prd_inside" == "1" ]]; then
        # PRD is inside the worktree already — ensure it's committed/tracked so
        # git stash -u can't hide it during the next init.
        if ! git -C "$_pr_real" ls-files --error-unmatch "$PRD_PATH" >/dev/null 2>&1; then
          echo "[queue] PRD is inside the worktree but UNtracked — committing it on branch '$_branch' so it survives init's git-stash."
          git -C "$_pr_real" add "$PRD_PATH" \
            && git -C "$_pr_real" commit -q -m "queue: track PRD $(basename "$PRD_PATH") for dependent run on $_branch" \
            && echo "[queue]   ✓ committed."
        fi
        PRD_PATH="$(cd "$(dirname "$PRD_PATH")" && pwd)/$(basename "$PRD_PATH")"
      else
        # PRD lives OUTSIDE the loop's worktree (the classic footgun). Import it
        # onto the loop's branch so the dependent run inherits both the file and
        # the previous PRD's committed code.
        echo "[queue] PRD authored outside the loop's worktree ('$_pr_real', branch '$_branch')."
        echo "[queue]   Auto-importing → $_dest_rel and committing on branch '$_branch' so the dependent run inherits the previous PRD's code."
        mkdir -p "$(dirname "$_dest_abs")"
        if [[ -e "$_dest_abs" ]] && ! cmp -s "$PRD_PATH" "$_dest_abs"; then
          echo "[queue]   NOTE: a different $_dest_rel already exists on this branch — overwriting with the queued version."
        fi
        cp "$PRD_PATH" "$_dest_abs"
        git -C "$_pr_real" add "$_dest_rel" \
          && git -C "$_pr_real" commit -q -m "queue: import PRD $(basename "$PRD_PATH") onto $_branch for dependent run (inherits prior PRD code)" \
          && echo "[queue]   ✓ imported + committed on '$_branch'."
        PRD_PATH="$_dest_abs"
      fi
    fi

    # Optional remaining ARGS become init_args passed to ralph_init.sh
    EXTRA_ARGS=("${ARGS[@]:1}")

    ensure_queue
    ID="$(gen_id "$PRD_PATH")"
    TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    # Build JSON-safe init_args array
    INIT_ARGS_JSON='[]'
    if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
      INIT_ARGS_JSON="$(python3 -c "import json,sys; print(json.dumps(sys.argv[1:]))" "${EXTRA_ARGS[@]}")"
    fi

    python3 - "$QUEUE_FILE" "$ID" "$PRD_PATH" "$TS" "$INIT_ARGS_JSON" <<'PY'
import json, sys
qfile, qid, prd, ts, init_args_json = sys.argv[1:]
with open(qfile) as f:
    q = json.load(f)
q.setdefault('version', 1)
q.setdefault('entries', [])
q['entries'].append({
    'id': qid,
    'prd_path': prd,
    'added_at': ts,
    'status': 'pending',
    'init_args': json.loads(init_args_json),
})
with open(qfile, 'w') as f:
    json.dump(q, f, indent=2)
PY
    echo "[queue] added: $ID -> $PRD_PATH"
    echo "[queue] file:  $QUEUE_FILE"
    # Show current queue
    "$SCRIPT_DIR/ralph_queue.sh" list --project-root "$PROJECT_ROOT"
    ;;

  list)
    if [[ ! -f "$QUEUE_FILE" ]]; then
      echo "[queue] $(basename "$PROJECT_ROOT"): no queue (empty)"
      exit 0
    fi
    echo "[queue] $(basename "$PROJECT_ROOT"):"
    python3 - "$QUEUE_FILE" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    q = json.load(f)
entries = q.get('entries', [])
if not entries:
    print('  (empty)')
else:
    print(f'  {len(entries)} pending PRD(s):')
    for i, e in enumerate(entries, 1):
        prd = e.get('prd_path', '?')
        added = e.get('added_at', '?')
        st = e.get('status', 'pending')
        print(f'   {i}. [{st}] {prd}')
        print(f'      id={e.get("id","?")}  added={added}')
PY
    ;;

  peek)
    # Print the absolute prd_path of the FIRST pending entry, or empty + exit 1 if empty.
    if [[ ! -f "$QUEUE_FILE" ]]; then
      exit 1
    fi
    python3 - "$QUEUE_FILE" <<'PY' || exit 1
import json, sys
with open(sys.argv[1]) as f:
    q = json.load(f)
for e in q.get('entries', []):
    if e.get('status', 'pending') == 'pending':
        print(e['prd_path'])
        # Also print init args (one per line) on subsequent lines
        for a in e.get('init_args', []):
            print(a)
        sys.exit(0)
sys.exit(1)
PY
    ;;

  pop)
    # Remove the first pending entry and print its prd_path (and init args, one per line).
    if [[ ! -f "$QUEUE_FILE" ]]; then
      exit 1
    fi
    python3 - "$QUEUE_FILE" <<'PY' || exit 1
import json, sys
qfile = sys.argv[1]
with open(qfile) as f:
    q = json.load(f)
entries = q.get('entries', [])
for i, e in enumerate(entries):
    if e.get('status', 'pending') == 'pending':
        # Pop it
        popped = entries.pop(i)
        with open(qfile, 'w') as f:
            json.dump(q, f, indent=2)
        print(popped['prd_path'])
        for a in popped.get('init_args', []):
            print(a)
        sys.exit(0)
sys.exit(1)
PY
    ;;

  remove)
    if [[ ${#ARGS[@]} -lt 1 ]]; then
      echo "Usage: ralph_queue.sh remove <position-or-id>" >&2
      exit 2
    fi
    TARGET="${ARGS[0]}"
    if [[ ! -f "$QUEUE_FILE" ]]; then
      echo "[queue] empty"
      exit 0
    fi
    python3 - "$QUEUE_FILE" "$TARGET" <<'PY'
import json, sys
qfile, target = sys.argv[1:]
with open(qfile) as f:
    q = json.load(f)
entries = q.get('entries', [])
removed = None
# Try as 1-based position
try:
    idx = int(target) - 1
    if 0 <= idx < len(entries):
        removed = entries.pop(idx)
except ValueError:
    pass
# Fall back to id match
if removed is None:
    for i, e in enumerate(entries):
        if e.get('id') == target:
            removed = entries.pop(i)
            break
if removed is None:
    print(f'[queue] no entry matched: {target}')
    sys.exit(1)
with open(qfile, 'w') as f:
    json.dump(q, f, indent=2)
print(f'[queue] removed: {removed.get("id")} -> {removed.get("prd_path")}')
PY
    "$SCRIPT_DIR/ralph_queue.sh" list --project-root "$PROJECT_ROOT"
    ;;

  clear)
    ensure_queue
    python3 - "$QUEUE_FILE" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    q = json.load(f)
q['entries'] = []
with open(sys.argv[1], 'w') as f:
    json.dump(q, f, indent=2)
print('[queue] cleared')
PY
    ;;

  queues)
    # List EVERY named queue (= every ralph worktree) for this project, with its
    # branch, worktree path, and pending-count. This is the "show all my parallel
    # loops' queues" view for the multi-worktree workflow.
    if ! type wt_list >/dev/null 2>&1; then
      echo "[queue] worktree helpers unavailable (old install) — only the single in-place queue exists." >&2
      "$SCRIPT_DIR/ralph_queue.sh" list --project-root "$PROJECT_ROOT"
      exit 0
    fi
    _origin="$(wt_resolve_origin_repo "${PROJECT_ROOT:-$PWD}")"
    _any=0
    while IFS=$'\t' read -r _b _p; do
      [[ -z "$_b" ]] && continue
      _any=1
      _qf="$_p/.ralph/queue.json"
      _pending="0"
      if [[ -f "$_qf" ]]; then
        _pending="$(python3 -c "import json;print(sum(1 for e in json.load(open('$_qf')).get('entries',[]) if e.get('status','pending')=='pending'))" 2>/dev/null || echo 0)"
      fi
      printf '%-45s pending=%-3s %s\n' "$_b" "$_pending" "$_p"
    done < <(wt_list "$_origin" | grep -E '^ralph/' || true)
    if [[ "$_any" == "0" ]]; then
      echo "[queue] no ralph worktrees for this project. The in-place queue is:"
      "$SCRIPT_DIR/ralph_queue.sh" list --project-root "$PROJECT_ROOT" 2>/dev/null || echo "  (none)"
    fi
    ;;

  *)
    echo "Unknown command: $CMD" >&2
    echo "Usage: ralph_queue.sh {add|list|remove|peek|pop|clear|queues} [--branch ralph/...]" >&2
    exit 2
    ;;
esac
