#!/usr/bin/env bash
# _worktree.sh — git-worktree isolation for ralph/homer loops.
#
# PURPOSE (the "ralph swapped my Cursor branch" fix)
# ---------------------------------------------------
# Historically ralph_init.sh / homer_init.sh ran `git checkout -b ralph/<ts>`
# IN THE USER'S MAIN CHECKOUT. That hijacked the branch the user had open in
# Cursor and `git stash`ed their uncommitted work. So the user could not keep
# editing on main while a loop ran, and concurrent loops on one project were
# impossible (they'd all share one working tree).
#
# THE FIX: each loop gets its OWN git worktree — a separate physical directory
# that shares the same .git object store but checks out its own branch. The
# user's main checkout is NEVER touched: they keep editing main in Cursor while
# N loops churn away in N sibling worktree dirs, each on its own branch. Merge
# back at your leisure when a loop finishes (it stays on its branch, no auto
# push/merge — same as before).
#
# This file is PREFIX-AGNOSTIC (works for both ralph and homer). The prefix is
# derived from the skill dir name of the *_common.sh that sourced us, OR passed
# explicitly. All functions are pure helpers — they print results to stdout and
# never mutate global loop state.
#
# Layout of worktrees (siblings of the origin repo, never inside it so they
# can't recurse into git status / test globs):
#
#   <parent>/.<project>-worktrees/<branch-slug>/      <- the worktree checkout
#   <origin-repo>/                                    <- user's main checkout (untouched)
#
# e.g. origin /Users/me/src/MyApp on branch main, loop branch ralph/20260607-1530-feat-x
#   -> worktree /Users/me/src/.MyApp-worktrees/ralph-20260607-1530-feat-x/
#
# Enabled by: --worktree flag (init/run) OR env RALPH_WORKTREE=1 / HOMER_WORKTREE=1.
# Fully backward-compatible: if not enabled, nothing here runs and the old
# in-place behaviour is preserved verbatim.

# wt_branch_to_slug <branch> -> filesystem-safe slug
# "ralph/20260607-1530-feat-x" -> "ralph-20260607-1530-feat-x"
wt_branch_to_slug() {
  printf '%s' "$1" | sed 's|[^A-Za-z0-9._-]|-|g; s|--*|-|g; s|^-||; s|-$||'
}

# wt_worktrees_dir <origin_repo_root> -> the parent dir that holds all worktrees
# for this project. Sibling of the repo, hidden, named after the project.
wt_worktrees_dir() {
  local origin="$1"
  local parent base
  parent="$(cd "$origin/.." && pwd)"
  base="$(basename "$origin")"
  printf '%s/.%s-worktrees' "$parent" "$base"
}

# wt_resolve_origin_repo [start_dir]
#   Resolve the TOP-LEVEL git repo working dir from start_dir (default PWD).
#   If start_dir is already inside a worktree, this returns the WORKTREE's own
#   toplevel (which is correct — it's a valid checkout). Prints abs path.
wt_resolve_origin_repo() {
  local start="${1:-$PWD}"
  ( cd "$start" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null ) || printf '%s' "$start"
}

# wt_is_git_repo [start_dir]
#   Return 0 (success) iff start_dir (default PWD) is inside a git work tree
#   that has at least one commit — i.e. worktree isolation is actually usable.
#   Worktrees REQUIRE git + a base commit (`git worktree add` needs a ref). The
#   init scripts call this to AUTO-FALL-BACK to an in-place loop (with a loud
#   warning) when worktree isolation can't apply, instead of hard-failing. This
#   is what makes "worktree ON by default" safe for non-git / fresh projects.
wt_is_git_repo() {
  local start="${1:-$PWD}"
  ( cd "$start" 2>/dev/null \
      && git rev-parse --is-inside-work-tree >/dev/null 2>&1 \
      && git rev-parse --verify --quiet HEAD >/dev/null 2>&1 )
}

# wt_main_worktree_root <any_repo_dir>
#   Return the path of the MAIN worktree (the original clone), regardless of
#   which worktree we're standing in. `git worktree list` lists the main one
#   first. Used so we always create sibling worktrees off the real repo, never
#   off another worktree (which would nest them).
wt_main_worktree_root() {
  local repo="$1"
  ( cd "$repo" 2>/dev/null && git worktree list --porcelain 2>/dev/null \
      | awk '/^worktree /{print $2; exit}' ) || printf '%s' "$repo"
}

# wt_ensure <origin_repo> <branch> [base_ref]
#   Ensure a worktree exists for <branch>, creating <branch> off base_ref
#   (default: current HEAD of the main worktree) if it doesn't exist yet.
#   Idempotent: if the worktree already exists, returns its path. If <branch>
#   exists but isn't checked out in any worktree, checks it out into a new
#   worktree. Prints the ABSOLUTE worktree path on stdout. Returns non-zero on
#   hard failure (caller should die).
#
#   SAFETY: never touches the user's main checkout. `git worktree add` only
#   creates a NEW directory + checks the branch out there.
wt_ensure() {
  local origin="$1" branch="$2" base_ref="${3:-}"
  local main_root slug wt_parent wt_path
  main_root="$(wt_main_worktree_root "$origin")"
  slug="$(wt_branch_to_slug "$branch")"
  wt_parent="$(wt_worktrees_dir "$main_root")"
  wt_path="$wt_parent/$slug"

  # Already a registered worktree at this exact path on this branch? Reuse it.
  if [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]]; then
    printf '%s' "$wt_path"
    return 0
  fi

  mkdir -p "$wt_parent" || return 1

  # Is the branch already checked out in SOME other worktree? If so we cannot
  # add a second worktree on the same branch — surface that clearly.
  if ( cd "$main_root" && git worktree list --porcelain 2>/dev/null \
        | grep -qE "^branch refs/heads/${branch//\//\\/}$" ); then
    # Branch is checked out elsewhere but not at our expected path. Find it.
    local existing
    existing="$( cd "$main_root" && git worktree list --porcelain 2>/dev/null \
        | awk -v b="refs/heads/$branch" '
            /^worktree /{w=$2}
            $0=="branch "b{print w; exit}' )"
    if [[ -n "$existing" && -d "$existing" ]]; then
      printf '%s' "$existing"
      return 0
    fi
  fi

  # Create the worktree. If the branch already exists, check it out; else create
  # it off base_ref (or current HEAD).
  if ( cd "$main_root" && git rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1 ); then
    ( cd "$main_root" && git worktree add "$wt_path" "$branch" >/dev/null 2>&1 ) || return 1
  else
    if [[ -n "$base_ref" ]]; then
      ( cd "$main_root" && git worktree add -b "$branch" "$wt_path" "$base_ref" >/dev/null 2>&1 ) || return 1
    else
      ( cd "$main_root" && git worktree add -b "$branch" "$wt_path" >/dev/null 2>&1 ) || return 1
    fi
  fi

  printf '%s' "$wt_path"
  return 0
}

# wt_remove <origin_repo> <branch>
#   Remove the worktree DIRECTORY for <branch> (keeps the branch + its commits).
#   Used by a future cleanup command; NOT called automatically on finish (the
#   loop intentionally leaves work on its branch for the user to merge).
wt_remove() {
  local origin="$1" branch="$2"
  local main_root slug wt_path
  main_root="$(wt_main_worktree_root "$origin")"
  slug="$(wt_branch_to_slug "$branch")"
  wt_path="$(wt_worktrees_dir "$main_root")/$slug"
  [[ -d "$wt_path" ]] || return 0
  ( cd "$main_root" && git worktree remove --force "$wt_path" >/dev/null 2>&1 ) || return 1
}

# wt_list <origin_repo>
#   Print "branch<TAB>path" for every ralph/homer worktree of this project.
wt_list() {
  local origin="$1" main_root
  main_root="$(wt_main_worktree_root "$origin")"
  ( cd "$main_root" && git worktree list --porcelain 2>/dev/null ) | awk '
    /^worktree /{w=$2}
    /^branch /{b=$2; sub("refs/heads/","",b); if (b ~ /^(ralph|homer)\//) print b"\t"w}
  '
}
