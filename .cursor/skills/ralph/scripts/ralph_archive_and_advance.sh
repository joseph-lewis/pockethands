#!/usr/bin/env bash
# ralph_archive_and_advance.sh — called from _loop_inner.sh after a CLEAN finish.
#
# Behaviour:
#   1. Read .ralph/state.json → require status in {completed, finished}.
#      For any other status (paused_max_failures, awaiting_human, killed, stopped),
#      HALT the queue: do nothing, exit 0 (queue stays as-is for user review).
#   2. Read the PRD slug from .ralph/prd.md or .ralph/config.json.
#   3. Rename .ralph/ → .ralph-<slug>/. If that target exists, suffix with -2, -3, …
#   4. Pop the next entry from .ralph-<slug>/queue.json (copy first, then remove from archive's queue).
#      Wait — the queue file is INSIDE .ralph/ which we just renamed. So we read it
#      from .ralph-<slug>/queue.json AND we must propagate the rest of the queue to the NEW
#      .ralph/ once it's initialised by ralph_init.sh.
#   5. Run ralph_init.sh <next-prd-path> --project-root <root> ... and copy over the remaining
#      queue entries.
#   6. Spawn `ralph_run.sh --project-root <root> --unlimited` detached.
#
# Usage:
#   ralph_archive_and_advance.sh --project-root <abs-path>
#
# Exit codes:
#   0 = archived (whether or not we advanced)
#   1 = error

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROJECT_ROOT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    *) echo "[archive] unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$PROJECT_ROOT" || ! -d "$PROJECT_ROOT/.ralph" ]]; then
  echo "[archive] no .ralph/ at $PROJECT_ROOT" >&2
  exit 1
fi

STATE="$PROJECT_ROOT/.ralph/state.json"
if [[ ! -f "$STATE" ]]; then
  echo "[archive] no state.json — nothing to do" >&2
  exit 0
fi

STATUS="$(python3 -c "import json; print(json.load(open('$STATE')).get('status','?'))" 2>/dev/null || echo unknown)"

case "$STATUS" in
  completed|finished)
    : # Clean finish — proceed.
    ;;
  paused_max_failures|awaiting_human|killed|stopped)
    echo "[archive] status=$STATUS — HALTING queue. Nothing archived, nothing started. Resolve and restart manually."
    exit 0
    ;;
  *)
    echo "[archive] status=$STATUS is unexpected — HALTING queue for safety."
    exit 0
    ;;
esac

# ----- Determine slug -----
PRD_PATH="$PROJECT_ROOT/.ralph/prd.md"
SLUG=""
if [[ -f "$PRD_PATH" ]]; then
  # First non-blank H1 in PRD, lowercased, non-alnum → hyphen.
  RAW="$(LC_ALL=C grep -m1 -E '^#[^#]' "$PRD_PATH" 2>/dev/null | sed -E 's/^#[[:space:]]*//')"
  if [[ -n "$RAW" ]]; then
    SLUG="$(echo "$RAW" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' '-' | sed -E 's/-+/-/g;s/^-//;s/-$//')"
    # Cap length so the dir name stays sane
    SLUG="${SLUG:0:60}"
  fi
fi
if [[ -z "$SLUG" ]]; then
  SLUG="run-$(date -u +%Y%m%d-%H%M%S)"
fi

# ----- Rename .ralph/ to .ralph-<slug>/  (with -N suffix if collision) -----
ARCHIVE_BASE="$PROJECT_ROOT/.ralph-$SLUG"
ARCHIVE="$ARCHIVE_BASE"
SUFFIX=2
while [[ -e "$ARCHIVE" ]]; do
  ARCHIVE="${ARCHIVE_BASE}-${SUFFIX}"
  SUFFIX=$((SUFFIX + 1))
done

# 2026-05-26 fix (archive-loss bug): the prior implementation did `mv` with no
# error check, then trusted that ralph_init.sh's downstream `git stash -u`
# wouldn't touch the renamed archive. Empirically that turned out to be wrong
# on macOS — `git stash -u` invokes `git clean` internally to remove untracked
# files after staging them, and under certain conditions (busy file handles,
# stale git-status cache) the archive directory was DELETED by `git clean`
# while its content was NOT actually committed to the stash. Result: silent
# total loss of forensic logs / pane.log / question history. Real work was
# preserved (Ralph commits per-iter so the code itself survived) but the
# debugging trail was destroyed. See AGENTS.md rule 5 + the postmortem note
# in `pockethands/docs/RALPH_ARCHIVE_LOSS_BUG_FIX.md`.
#
# Three layers of defense:
#   (a) mv must succeed — exit 1 on failure, no silent continuation.
#   (b) post-mv sanity check confirms the archive directory has the expected
#       state.json + queue.json contents BEFORE we run anything that might
#       touch it (ralph_init.sh runs git stash -u, which is the killer).
#   (c) snapshot the archive's critical metadata (queue.json + state.json +
#       prd.md) to a tarball under ~/.ralph-rescue/ BEFORE invoking
#       ralph_init.sh. If the archive disappears anyway, we can hand the
#       tarball back to the user. The tarball is small (typically <100 KB)
#       and self-GCs after 30 days.
#   The .gitignore-side fix lives in each project's .gitignore (must include
#   `.ralph-*` and `.ralph.*-done`). The init script ALSO refuses to run if
#   `.gitignore` doesn't ignore `.ralph-*` — see ralph_init.sh new check.

if ! mv "$PROJECT_ROOT/.ralph" "$ARCHIVE"; then
  echo "[archive] FATAL: mv .ralph -> $(basename "$ARCHIVE") failed. Aborting before any further damage." >&2
  echo "[archive]   Leaving .ralph/ in place; queue not advanced. User must investigate." >&2
  exit 1
fi
echo "[archive] $PROJECT_ROOT/.ralph -> $(basename "$ARCHIVE")"

# Sanity: confirm critical files came across with the mv (not lost to a race).
if [[ ! -d "$ARCHIVE" ]] || [[ ! -f "$ARCHIVE/state.json" ]]; then
  echo "[archive] FATAL: mv reported success but $ARCHIVE/{,state.json} is missing." >&2
  echo "[archive]   This indicates a filesystem race or external interference." >&2
  exit 1
fi

# Snapshot critical metadata to ~/.ralph-rescue/ as a tarball — if anything
# downstream destroys the archive (the git-clean bug above) we still have
# the queue.json + state.json + prd.md to hand back to the user.
RESCUE_DIR="$HOME/.ralph-rescue"
mkdir -p "$RESCUE_DIR"
RESCUE_TS="$(date -u +%Y%m%dT%H%M%SZ)"
RESCUE_TARBALL="$RESCUE_DIR/$(basename "$PROJECT_ROOT")-$(basename "$ARCHIVE")-$RESCUE_TS.tar.gz"
# Tar only the small metadata files we'd need to reconstruct state.
# Skip iterations/ — those are the bulky forensic logs (the very ones that
# might be lost, but they're too large to keep N copies of indefinitely).
tar -czf "$RESCUE_TARBALL" \
    -C "$(dirname "$ARCHIVE")" \
    --exclude="$(basename "$ARCHIVE")/iterations" \
    --exclude="$(basename "$ARCHIVE")/SUMMARY.md" \
    "$(basename "$ARCHIVE")" 2>/dev/null \
  && echo "[archive]   rescue snapshot: $RESCUE_TARBALL ($(du -k "$RESCUE_TARBALL" | cut -f1) KB)" \
  || echo "[archive]   warning: rescue snapshot tar failed (non-fatal)"

# GC rescue tarballs older than 30 days (lazy, on each archive op).
find "$RESCUE_DIR" -name '*.tar.gz' -mtime +30 -delete 2>/dev/null || true

# ----- Pop next queued PRD from the archive's queue.json -----
ARCHIVED_QUEUE="$ARCHIVE/queue.json"
if [[ ! -f "$ARCHIVED_QUEUE" ]]; then
  # LOUD DIAGNOSTIC (2026-06-04): a MISSING queue.json here used to silently end
  # the advance, dropping every remaining queued PRD. The root cause was
  # `git stash -u` deleting the un-ignored archive dir's files (fixed in
  # ralph_init.sh's ensure_ralph_gitignore). If we STILL hit this, scream why
  # and try to recover from the rescue tarball before giving up.
  echo "[archive] ⚠️  NO queue.json in archive ($ARCHIVED_QUEUE)." >&2
  echo "[archive]     Archive dir contents:" >&2
  ls -la "$ARCHIVE" >&2 2>/dev/null || true
  # Self-diagnose the likely cause: is .ralph-* git-ignored? If not, that's it.
  if command -v git >/dev/null 2>&1 && git -C "$PROJECT_ROOT" rev-parse >/dev/null 2>&1; then
    if ! git -C "$PROJECT_ROOT" check-ignore -q ".ralph-probe" 2>/dev/null; then
      echo "[archive]     ROOT CAUSE LIKELY: .ralph-* is NOT git-ignored in $PROJECT_ROOT/.gitignore." >&2
      echo "[archive]     => git stash -u / git clean reaped the archive's files." >&2
      echo "[archive]     => Add '.ralph-*' and '.homer-*' to .gitignore (ralph_init now does this)." >&2
    fi
  fi
  # Attempt rescue: newest tarball for THIS archive in ~/.ralph-rescue/.
  _RESCUE_DIR="$HOME/.ralph-rescue"
  _RESCUE_HIT="$(ls -t "$_RESCUE_DIR/$(basename "$PROJECT_ROOT")-$(basename "$ARCHIVE")"-*.tar.gz 2>/dev/null | head -1 || true)"
  if [[ -n "$_RESCUE_HIT" && -f "$_RESCUE_HIT" ]]; then
    echo "[archive]     Found rescue snapshot: $_RESCUE_HIT — restoring queue.json from it." >&2
    _TMP_RESTORE="$(mktemp -d -t ralph_restore.XXXXXX)"
    if tar -xzf "$_RESCUE_HIT" -C "$_TMP_RESTORE" 2>/dev/null \
       && [[ -f "$_TMP_RESTORE/$(basename "$ARCHIVE")/queue.json" ]]; then
      cp "$_TMP_RESTORE/$(basename "$ARCHIVE")/queue.json" "$ARCHIVED_QUEUE"
      [[ -f "$_TMP_RESTORE/$(basename "$ARCHIVE")/state.json" && ! -f "$ARCHIVE/state.json" ]] \
        && cp "$_TMP_RESTORE/$(basename "$ARCHIVE")/state.json" "$ARCHIVE/state.json"
      echo "[archive]     ✓ queue.json restored from rescue snapshot — advance can proceed." >&2
    fi
    rm -rf "$_TMP_RESTORE" 2>/dev/null || true
  fi
  # If STILL no queue.json after rescue attempt, give up (but loudly).
  if [[ ! -f "$ARCHIVED_QUEUE" ]]; then
    echo "[archive] no queue.json in archive (and no rescue available) — nothing more to do." >&2
    exit 0
  fi
fi

# Read the PRD path the just-completed loop was running. ralph_init.sh records
# this in state.json as `running_prd_path` (added 2026-05-25 fix). When present,
# we use it for TWO reasons:
#   (1) Self-heal: mark the matching queue.json entry as status=completed
#       (since the loop didn't get a chance to — that's the bug we're fixing).
#   (2) Safety net: if the next-pending entry's prd_path == this path, REFUSE
#       to start it (clear infinite-loop sign — happened on 2026-05-25 with
#       POCKETHANDS_FCM_SERVER_PLAN).
ARCHIVED_STATE="$ARCHIVE/state.json"
JUST_COMPLETED_PRD=""
if [[ -f "$ARCHIVED_STATE" ]]; then
  JUST_COMPLETED_PRD="$(python3 -c "import json; print(json.load(open('$ARCHIVED_STATE')).get('running_prd_path','') or '')" 2>/dev/null || echo "")"
fi

if [[ -n "$JUST_COMPLETED_PRD" ]]; then
  echo "[archive] just-completed PRD: $JUST_COMPLETED_PRD"
  # Self-heal: mark this PRD's entry in the archive queue as completed.
  python3 - "$ARCHIVED_QUEUE" "$JUST_COMPLETED_PRD" <<'PY' || true
import json, sys
qpath, prd_abs = sys.argv[1:]
try:
    with open(qpath) as f:
        q = json.load(f)
except Exception:
    sys.exit(0)
changed = False
for e in q.get('entries', []):
    if e.get('prd_path') == prd_abs and e.get('status', 'pending') != 'completed':
        e['status'] = 'completed'
        changed = True
if changed:
    with open(qpath, 'w') as f:
        json.dump(q, f, indent=2)
    print(f"[archive] marked queue entry as completed: {prd_abs}", file=sys.stderr)
PY
fi

# ----- Build the SHIPPED-SET (2026-06-03 fix: cross-run repop guard) -----
# The single-PRD safety net below only catches re-running the PRD that JUST
# completed. It does NOT catch advancing to a PRD that shipped in an EARLIER
# archived run — which is exactly how a completed PRD got re-popped (a queue
# entry left as 'pending'/'active' for a PRD whose work is already in the tree).
#
# Defense: scan EVERY archived run (.ralph-<slug>/state.json) and collect the
# `running_prd_path` of any whose status is completed/finished. The selector
# below treats every path in this set as already-shipped: it marks the matching
# queue entry completed AND skips past it to the next genuinely-pending PRD, so
# the queue SELF-HEALS and advances correctly instead of re-running shipped work.
SHIPPED_SET_FILE="$(mktemp -t ralph_shipped.XXXXXX)"
# Include the just-completed PRD too (its archive is $ARCHIVE, scanned below).
python3 - "$PROJECT_ROOT" "$SHIPPED_SET_FILE" <<'PY' || true
import json, sys, glob, os
project_root, out_path = sys.argv[1:]
shipped = set()
for state_file in glob.glob(os.path.join(project_root, '.ralph-*', 'state.json')):
    try:
        with open(state_file) as f:
            s = json.load(f)
    except Exception:
        continue
    if s.get('status') in ('completed', 'finished'):
        p = s.get('running_prd_path') or ''
        if p:
            shipped.add(p)
with open(out_path, 'w') as f:
    for p in sorted(shipped):
        f.write(p + '\n')
PY
SHIPPED_COUNT="$(wc -l < "$SHIPPED_SET_FILE" 2>/dev/null | tr -d ' ' || echo 0)"
echo "[archive] shipped-set: $SHIPPED_COUNT previously-completed PRD(s) (cross-run repop guard)"

# Read first pending entry that is NOT already shipped. Entries marked
# completed/active/failed are skipped (correct post-2026-05-25 behavior); entries
# whose prd_path is in the shipped-set are SELF-HEALED to completed in the archive
# queue and skipped (cross-run repop guard, 2026-06-03).
NEXT_OUTPUT="$(python3 - "$ARCHIVED_QUEUE" "$SHIPPED_SET_FILE" <<'PY' || true
import json, sys
qpath, shipped_path = sys.argv[1:]
with open(qpath) as f:
    q = json.load(f)
try:
    with open(shipped_path) as f:
        shipped = {line.strip() for line in f if line.strip()}
except Exception:
    shipped = set()

healed = False
chosen = None
for e in q.get('entries', []):
    if e.get('status', 'pending') != 'pending':
        continue
    if e.get('prd_path') in shipped:
        # Already shipped in a prior run but left pending — self-heal + skip.
        e['status'] = 'completed'
        healed = True
        print(f"[archive] skipping already-shipped pending PRD: {e.get('prd_path')}", file=sys.stderr)
        continue
    chosen = e
    break

# Persist any self-heal so the propagated queue is correct and does not loop.
if healed:
    with open(qpath, 'w') as f:
        json.dump(q, f, indent=2)

if chosen is None:
    sys.exit(1)
print(chosen['prd_path'])
for a in chosen.get('init_args', []):
    print(a)
sys.exit(0)
PY
)"
rm -f "$SHIPPED_SET_FILE"

if [[ -z "$NEXT_OUTPUT" ]]; then
  echo "[archive] queue is empty (no pending entries) — nothing more to do."
  exit 0
fi

NEXT_PRD="$(echo "$NEXT_OUTPUT" | head -1)"

# Safety net: refuse to start the SAME PRD that just completed. This catches
# the case where the self-heal above couldn't run (e.g. running_prd_path
# missing from state.json on legacy runs) OR a misfiled queue entry.
# 2026-05-25 fix.
if [[ -n "$JUST_COMPLETED_PRD" && "$NEXT_PRD" == "$JUST_COMPLETED_PRD" ]]; then
  echo "[archive] 🛑 REFUSING to advance: next-pending PRD is the same as the just-completed one." >&2
  echo "[archive]    PRD path: $NEXT_PRD" >&2
  echo "[archive]    This is the bug-symptom (queue entry was never marked completed)." >&2
  echo "[archive]    Mark the entry manually with: bash $SCRIPT_DIR/ralph_queue.sh remove 1" >&2
  echo "[archive]    Or edit $ARCHIVED_QUEUE and set the entry's status to 'completed'." >&2
  # Also propagate the rest of the queue (everything EXCEPT this looping PRD) to .ralph/
  # so the user can manually fix and re-trigger. We can't init a fresh .ralph/ here
  # because there's no valid next PRD to init on, so just put the queue in place.
  # NB: .ralph/ was renamed to $ARCHIVE — there's no .ralph/ at all right now.
  # The user has to manually re-init. Print clear instructions:
  echo "[archive]    .ralph/ has been renamed to $(basename "$ARCHIVE"). No new loop started." >&2
  echo "[archive]    To resume: edit $ARCHIVED_QUEUE (set bad entry status=completed)," >&2
  echo "[archive]    then re-run: bash $SCRIPT_DIR/ralph_archive_and_advance.sh --project-root $PROJECT_ROOT" >&2
  echo "[archive]    OR manually init the next PRD via: bash $SCRIPT_DIR/ralph_init.sh <prd-path> --project-root $PROJECT_ROOT" >&2
  exit 0
fi
# Read remaining lines into NEXT_INIT_ARGS array.
# NOTE: 'mapfile' / 'readarray' is a Bash 4+ builtin and NOT available on macOS
# default /bin/bash (3.2). Using a portable read-loop instead. This was the
# original auto-advance failure (2026-05-22 incident — see guardrails.md).
NEXT_INIT_ARGS=()
while IFS= read -r _arg; do
  [[ -n "$_arg" ]] && NEXT_INIT_ARGS+=("$_arg")
done < <(echo "$NEXT_OUTPUT" | tail -n +2)

if [[ ! -f "$NEXT_PRD" ]]; then
  echo "[archive] queued PRD no longer exists: $NEXT_PRD"
  echo "[archive] skipping (NOT removing from queue) — please remove manually with /ralph-queue-remove 1"
  exit 0
fi

echo "[archive] next queued PRD: $NEXT_PRD"

# ----- Init the next PRD's .ralph/ IN PLACE, on the SAME worktree+branch -----
# CRITICAL (2026-06-09 fix — see QUEUE_ADVANCE_FALSENEG_BUG_2026-06-09.md):
# The queued PRD must INHERIT every commit the just-finished loop made. The ONLY
# way that holds is to re-init IN PLACE: same worktree dir ($PROJECT_ROOT),
# SAME branch (already checked out here). If we let ralph_init.sh run in its
# default worktree mode it would instead spin up a BRAND-NEW worktree branched
# off the origin repo's default branch — which (a) does NOT inherit the prior
# PRD's code, and (b) writes .ralph/ into that NEW dir, so the post-init check
# below (which looks at $PROJECT_ROOT/.ralph) falsely reports "init failed" and
# aborts the advance. Both were real bugs. The fix: pin init to in-place mode
# on the finished branch.
#
# $PROJECT_ROOT is ALREADY the finished loop's worktree, ALREADY checked out on
# its branch. Capture that branch and force ralph_init.sh to reuse it in place.
ADVANCE_BRANCH="$(git -C "$PROJECT_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")"
if [[ -z "$ADVANCE_BRANCH" || "$ADVANCE_BRANCH" == "HEAD" ]]; then
  echo "[archive] WARN: could not resolve current branch of $PROJECT_ROOT (got '$ADVANCE_BRANCH')." >&2
  echo "[archive]       Falling back to init's default branch handling (may not inherit prior code)." >&2
fi

# ralph_init.sh runs in $PWD by default; pass --project-root explicitly.
# --no-worktree: do NOT create a new worktree — re-init the existing one in place.
# --branch <finished>: reuse the SAME branch so the new loop sees all prior commits.
echo "[archive] running ralph_init.sh on next PRD (IN PLACE on branch '${ADVANCE_BRANCH:-<default>}')..."
INPLACE_ARGS=( --project-root "$PROJECT_ROOT" --no-worktree )
if [[ -n "$ADVANCE_BRANCH" && "$ADVANCE_BRANCH" != "HEAD" ]]; then
  INPLACE_ARGS+=( --branch "$ADVANCE_BRANCH" )
fi
# Portable: only append NEXT_INIT_ARGS if non-empty (Bash 3.2 set -u safe).
if [[ ${#NEXT_INIT_ARGS[@]} -gt 0 ]]; then
  if ! "$SCRIPT_DIR/ralph_init.sh" "$NEXT_PRD" "${INPLACE_ARGS[@]}" "${NEXT_INIT_ARGS[@]}"; then
    echo "[archive] ralph_init.sh failed for $NEXT_PRD — leaving queue intact." >&2
    exit 1
  fi
else
  if ! "$SCRIPT_DIR/ralph_init.sh" "$NEXT_PRD" "${INPLACE_ARGS[@]}"; then
    echo "[archive] ralph_init.sh failed for $NEXT_PRD — leaving queue intact." >&2
    exit 1
  fi
fi

# Sanity-check: ralph_init.sh just wrote .ralph/ in $PROJECT_ROOT (guaranteed now
# that we forced --no-worktree, so init can NOT have relocated PROJECT_ROOT to a
# different worktree dir). queue.json is written by the next block, not init.
if [[ ! -f "$PROJECT_ROOT/.ralph/config.json" ]] || [[ ! -f "$PROJECT_ROOT/.ralph/state.json" ]]; then
  echo "[archive] ERROR: ralph_init.sh returned 0 but $PROJECT_ROOT/.ralph/{config,state}.json missing — aborting." >&2
  echo "[archive]   (If this recurs, check that --no-worktree is honored by ralph_init.sh and that PROJECT_ROOT is the finished worktree.)" >&2
  exit 1
fi

# Verify in-place inheritance actually held: the new loop's branch must still be
# the finished branch (so it carries prior commits). Warn loudly if it drifted.
_post_branch="$(git -C "$PROJECT_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")"
if [[ -n "$ADVANCE_BRANCH" && "$ADVANCE_BRANCH" != "HEAD" && "$_post_branch" != "$ADVANCE_BRANCH" ]]; then
  echo "[archive] WARN: after init, branch is '$_post_branch' but expected '$ADVANCE_BRANCH'." >&2
  echo "[archive]       The queued PRD may NOT have inherited the previous PRD's code. Investigate before trusting the run." >&2
fi

# ----- Propagate queue entries to the new .ralph/queue.json -----
# Carry over ALL non-completed entries. Mark the one we just popped (the
# one ralph_init.sh just initialized for) as status=active so future
# archive_and_advance calls can correctly identify which entry is in-flight.
# Skip entries marked status=completed/failed (they're historical).
NEW_QUEUE="$PROJECT_ROOT/.ralph/queue.json"
python3 - "$ARCHIVED_QUEUE" "$NEW_QUEUE" "$NEXT_PRD" <<'PY'
import json, sys
src, dst, active_prd = sys.argv[1:]
with open(src) as f:
    sq = json.load(f)
entries = sq.get('entries', [])
new_entries = []
marked_active = False
for e in entries:
    st = e.get('status', 'pending')
    if st in ('completed', 'failed'):
        # Historical — skip. (Keeps the queue.json from growing forever.)
        continue
    if not marked_active and st == 'pending' and e.get('prd_path') == active_prd:
        # This is the entry we just started — mark active.
        e['status'] = 'active'
        marked_active = True
    new_entries.append(e)
out = {'version': 1, 'entries': new_entries}
with open(dst, 'w') as f:
    json.dump(out, f, indent=2)
PY

# Also clear the archive's queue entries field (the queue itself was a
# point-in-time snapshot belonging to the archived loop; the live queue
# now lives in the new .ralph/queue.json). We keep the file present
# (with an empty entries list) so any tooling pointing at the archive
# doesn't NPE — but it should be treated as historical.
python3 - "$ARCHIVED_QUEUE" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    q = json.load(f)
q['entries'] = []
with open(sys.argv[1], 'w') as f:
    json.dump(q, f, indent=2)
PY

# ----- Kick off the new loop -----
# CRITICAL (2026-05-22 fix): we are called from inside _loop_inner.sh of the
# FINISHED loop, which is about to exit. A naive `ralph_run.sh ... &; disown`
# leaves the new ralph_run.sh as a child of the dying _loop_inner.sh — when
# the parent exits, the kernel can deliver SIGHUP to the orphaned child
# before nohup completes its dance, killing the new loop silently. This was
# the auto-advance failure observed when the previous E2E PRD completed and
# the queued batch-push PRD never started.
#
# Fix: use the proven `ralph_detached_spawn.sh` double-fork (the same path
# the watchdog daemon uses to survive launchd reaping). PPID becomes 1,
# new session, new process group — survives ALL parent deaths.
echo "[archive] starting new Ralph loop for $NEXT_PRD (via detached spawn)..."
SPAWN_LOG="$PROJECT_ROOT/.ralph/iterations/queue-advance-spawn.log"
mkdir -p "$(dirname "$SPAWN_LOG")"
bash "$SCRIPT_DIR/ralph_detached_spawn.sh" "$SPAWN_LOG" \
  "$SCRIPT_DIR/ralph_run.sh" --project-root "$PROJECT_ROOT" --unlimited --from-queue-advance

# ----- Smoke-test: confirm the new loop actually came up -----
# `ralph_run.sh` writes loop.lock with the backgrounded PID, then exits.
# The nohup'd _loop_inner.sh starts writing to runner.log within ~10s.
#
# Timeout raised to 60s (30×2s) from the original 30s:
# • The claude-tmux runner runs MCP preflight (~12s) before backgrounding
#   _loop_inner.sh, which then takes another few seconds before runner.log
#   appears. 30s was too tight — the smoke-test failed even on successful
#   spawns, producing spurious failed_to_start entries. 60s is generous
#   for all three runner kinds (claude-tmux, python, openhands-conversation).
#
# Two-signal check (unchanged from before):
# • runner.log non-empty → definitive success, break early.
# • live PID in loop.lock → provisional; confirmed at end of window.
#   (2026-05-23 regression: a briefly-alive PID that dies mid-window would
#   have set SPAWN_OK=1 prematurely under the old logic. Final check remains.)
echo "[archive] waiting up to 60s for new loop to come up (claude-tmux MCP preflight can take ~15s)..."
NEW_LOCK="$PROJECT_ROOT/.ralph/loop.lock"
NEW_RUNNER_LOG="$PROJECT_ROOT/.ralph/iterations/runner.log"
SPAWN_OK=0
SAW_LIVE_PID=0
for i in $(seq 1 30); do
  sleep 2
  if [[ -s "$NEW_RUNNER_LOG" ]]; then
    SPAWN_OK=1
    echo "[archive] new loop wrote runner.log after ${i}x2s ($((i*2))s)."
    break
  fi
  if [[ -f "$NEW_LOCK" ]]; then
    NEW_PID="$(head -1 "$NEW_LOCK" 2>/dev/null || echo 0)"
    if [[ "$NEW_PID" =~ ^[0-9]+$ ]] && kill -0 "$NEW_PID" 2>/dev/null; then
      SAW_LIVE_PID=1
    fi
  fi
done
# End-of-window final check: if no runner.log content materialised, the
# loop must STILL have a live PID right now to qualify as alive.
if (( SPAWN_OK == 0 )); then
  FINAL_PID="$(head -1 "$NEW_LOCK" 2>/dev/null || echo 0)"
  if [[ "$FINAL_PID" =~ ^[0-9]+$ ]] && kill -0 "$FINAL_PID" 2>/dev/null; then
    SPAWN_OK=1
    echo "[archive] new loop PID=$FINAL_PID still alive at end of 60s window (runner.log not yet written — MCP preflight still in progress; this is normal for claude-tmux)."
  elif (( SAW_LIVE_PID == 1 )); then
    echo "[archive] WARN: PID was alive briefly but died during smoke-test; treating as failed_to_start." >&2
  fi
fi

if [[ "$SPAWN_OK" -eq 0 ]]; then
  echo "[archive] WARN: new loop did NOT come up within 60s." >&2
  echo "[archive]   See spawn log: $SPAWN_LOG" >&2
  # DIAGNOSTIC (2026-06-03): the opaque "no lock/log within 60s" message hid the
  # REAL cause more than once. The grandchild (ralph_run.sh) writes its error to
  # $SPAWN_LOG before dying — e.g. "Unknown flag: --from-queue-advance" (a
  # caller/callee flag mismatch). Surface the spawn-log tail directly into the
  # archive log AND into state.json so the failure is self-diagnosing.
  SPAWN_TAIL=""
  if [[ -s "$SPAWN_LOG" ]]; then
    echo "[archive]   ---- last 20 lines of spawn log (the actual error is here) ----" >&2
    tail -n 20 "$SPAWN_LOG" >&2
    echo "[archive]   ---------------------------------------------------------------" >&2
    # Capture the last non-empty spawn-log line for state.json (most likely the error).
    SPAWN_TAIL="$(grep -v '^[[:space:]]*$' "$SPAWN_LOG" 2>/dev/null | tail -n1 || true)"
  else
    echo "[archive]   (spawn log is empty — the grandchild never wrote anything; check ralph_run.sh exists + is executable)" >&2
  fi
  echo "[archive]   Mark state.json status=failed_to_start so watchdog doesn't loop-spawn." >&2
  python3 - "$PROJECT_ROOT/.ralph/state.json" "$SPAWN_TAIL" <<'PY' || true
import json, sys
p = sys.argv[1]
spawn_tail = sys.argv[2] if len(sys.argv) > 2 else ''
with open(p) as f: s = json.load(f)
s['status'] = 'failed_to_start'
base = 'queue-advance spawn produced no lock/log within 60s'
# Append the spawn-log tail so the user/agent sees the REAL cause without
# having to hunt for the spawn log (it lives inside the freshly-init'd .ralph/).
s['last_error'] = f"{base} | spawn-log: {spawn_tail}" if spawn_tail else base
with open(p, 'w') as f: json.dump(s, f, indent=2)
PY
  # Do NOT exit 1 — the previous run WAS archived successfully. The user
  # needs to manually `ralph_run.sh --project-root <root>` to resume.
fi

echo "[archive] done. Previous run archived to: $ARCHIVE"
exit 0
