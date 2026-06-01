#!/usr/bin/env bash
#
# test_shell_timeout.sh — T12 configurable shell-timeout floor tests
# ------------------------------------------------------------------------------
# Verifies the DEFAULT_SHELL_TIMEOUT_SEC resolution wired into
#   .cursor/skills/ralph/scripts/_loop_inner.sh
# and the matching scaffold fields written by ralph_init.sh's config template.
#
# Acceptance (tracker T12):
#   (a) the default is 600 when loop.default_shell_timeout_sec is NOT set
#   (b) a config value of 900 is read correctly
#   (c) the env var RALPH_DEFAULT_SHELL_TIMEOUT_SEC is exported with the
#       resolved value
#
# It exercises the REAL resolution code in _loop_inner.sh via the
# RALPH_PRINT_SHELL_TIMEOUT_AND_EXIT test seam (prints the resolved floor + the
# exported env var, then exits before the loop body runs). It also runs the real
# ralph_init.sh end-to-end to confirm the scaffold carries the field with the
# 600 default in both the loop and runner.openhands blocks.
#
# Plain `set -e` shell test mirroring test_ralph_oracle_profile_resolution.sh:
# any failed assertion increments FAIL; the script exits non-zero if FAIL > 0.
# ------------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tests/scripts/ -> repo root is four levels up.
REPO_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
LOOP_INNER="$REPO_ROOT/.cursor/skills/ralph/scripts/_loop_inner.sh"
INIT="$REPO_ROOT/.cursor/skills/ralph/scripts/ralph_init.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }
command -v git     >/dev/null 2>&1 || { echo "SKIP: git not installed"; exit 0; }
[ -f "$LOOP_INNER" ] || { echo "FAIL: _loop_inner.sh under test not found: $LOOP_INNER" >&2; exit 1; }
[ -f "$INIT" ]       || { echo "FAIL: ralph_init.sh under test not found: $INIT" >&2; exit 1; }

# ---- helper: run _loop_inner.sh's resolution via the test seam ----------------
# Writes a minimal config.json containing $1 as the "loop" block (raw JSON
# fragment, may be empty), runs _loop_inner.sh up to the seam, and echoes its
# two-line output (DEFAULT_SHELL_TIMEOUT_SEC=... / RALPH_DEFAULT_SHELL_TIMEOUT_SEC=...).
run_seam() {
  local loop_block="$1"
  local dir; dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-shelltimeout.XXXXXX")"
  cat > "$dir/config.json" <<EOF
{
  "project_name": "t",
  "runner": { "kind": "claude-tmux" },
  "loop": { $loop_block }
}
EOF
  RALPH_PRINT_SHELL_TIMEOUT_AND_EXIT=1 \
    PROJECT_ROOT="$dir" \
    CONFIG="$dir/config.json" \
    bash "$LOOP_INNER" 2>/dev/null
  local rc=$?
  rm -rf "$dir"
  return $rc
}

seam_field() { printf '%s\n' "$1" | grep -E "^$2=" | head -1 | cut -d= -f2; }

# ============================================================================
echo "=== TEST 1: no config field -> default 600 ==="
OUT="$(run_seam '')" && {
  DV="$(seam_field "$OUT" DEFAULT_SHELL_TIMEOUT_SEC)"
  [ "$DV" = "600" ] && ok "default is 600 when unset (got '$DV')" || bad "default wrong (got '$DV')"
} || bad "TEST 1: seam exited non-zero (out: $OUT)"

echo "=== TEST 2: config value 900 -> read correctly ==="
OUT="$(run_seam '"default_shell_timeout_sec": 900')" && {
  DV="$(seam_field "$OUT" DEFAULT_SHELL_TIMEOUT_SEC)"
  [ "$DV" = "900" ] && ok "config 900 read correctly (got '$DV')" || bad "config 900 not read (got '$DV')"
} || bad "TEST 2: seam exited non-zero (out: $OUT)"

echo "=== TEST 3: RALPH_DEFAULT_SHELL_TIMEOUT_SEC exported with resolved value ==="
OUT="$(run_seam '"default_shell_timeout_sec": 900')" && {
  EV="$(seam_field "$OUT" RALPH_DEFAULT_SHELL_TIMEOUT_SEC)"
  [ "$EV" = "900" ] && ok "env var exported = resolved value 900 (got '$EV')" || bad "env var wrong (got '$EV')"
}
OUT="$(run_seam '')" && {
  EV="$(seam_field "$OUT" RALPH_DEFAULT_SHELL_TIMEOUT_SEC)"
  [ "$EV" = "600" ] && ok "env var exported = default 600 (got '$EV')" || bad "env var default wrong (got '$EV')"
}

echo "=== TEST 4: garbage config value falls back to 600 ==="
OUT="$(run_seam '"default_shell_timeout_sec": "not-a-number"')" && {
  DV="$(seam_field "$OUT" DEFAULT_SHELL_TIMEOUT_SEC)"
  [ "$DV" = "600" ] && ok "non-numeric value falls back to 600 (got '$DV')" || bad "no fallback on garbage (got '$DV')"
} || bad "TEST 4: seam exited non-zero (out: $OUT)"

echo "=== TEST 5: ralph_init.sh scaffold carries field=600 in loop + openhands ==="
if command -v jq >/dev/null 2>&1; then
  dir="$(mktemp -d "${TMPDIR:-/tmp}/ralph-shelltimeout-init.XXXXXX")"
  (
    cd "$dir"
    git init -q
    git config user.email ralph@local
    git config user.name  ralph
    printf '# PRD\n\n- [ ] T1 — do a thing.\n' > prd.md
    git add -A
    git commit -q -m seed >/dev/null 2>&1
  )
  if bash "$INIT" "$dir/prd.md" --project-root "$dir" --stack generic \
        --runner-kind openhands-conversation >"$dir/init.log" 2>&1; then
    CFG="$dir/.ralph/config.json"
    LV="$(jq -r '.loop.default_shell_timeout_sec' "$CFG" 2>/dev/null)"
    OV="$(jq -r '.runner.openhands.default_shell_timeout_sec' "$CFG" 2>/dev/null)"
    [ "$LV" = "600" ] && ok "scaffold loop.default_shell_timeout_sec == 600 (got '$LV')" || bad "loop scaffold wrong (got '$LV')"
    [ "$OV" = "600" ] && ok "scaffold runner.openhands.default_shell_timeout_sec == 600 (got '$OV')" || bad "openhands scaffold wrong (got '$OV')"
  else
    bad "TEST 5: ralph_init.sh exited non-zero"; cat "$dir/init.log" >&2
  fi
  rm -rf "$dir"
else
  echo "  SKIP: jq not installed — scaffold assertions skipped"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
