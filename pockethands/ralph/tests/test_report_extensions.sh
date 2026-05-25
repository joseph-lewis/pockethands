#!/usr/bin/env bash
# test_report_extensions.sh — unit test for T-RP-J4.7.
#
# Verifies the smart-extension hang-watchdog reporting surface added to the upstream
# Ralph skill script `~/.cursor/skills/ralph-progress/scripts/report.sh --json`
# (PRD §7.5 / §5.2 /progress shape).
#
# The skill script itself lives outside this repo (it is copied to the WSL server by
# `install_ralph_bin.sh`, T-RP-J2). This test pins its observable `--json` contract so
# a future edit that breaks the smart-extension reporting surface is caught immediately.
#
# What it asserts, by running `report.sh --project-root <fixture> --json` against two
# synthetic `.ralph/` fixtures and checking the output with `jq` + a Python schema check:
#   1. `hangs_detected[]` entries are enriched with elapsed_sec_at_kill / extensions_granted
#      / kill_reason, AND keep the legacy iter / killed_at / last_pane_excerpt keys.
#   2. kill_reason is derived correctly: max_total_reached (hard cap), productivity_check_failed
#      (denied [hang-watchdog] record), idle_stall (legacy hang text, no watchdog record).
#   3. The new top-level `extensions_granted_summary` field aggregates every iter that got
#      >=1 granted extension: total_extensions_granted + per-iter iters_with_extensions[].
#   4. Backwards-compat: when NO extension was ever granted, `extensions_granted_summary`
#      is OMITTED entirely (pre-2026-05-22 report shape preserved).
#   5. Human-readable mode renders a new "Extensions granted" section when total > 0.
#
# Override the script location with RALPH_REPORT_SH if it is not at the default path.
# Exit 0 = all assertions pass; non-zero = failure (with a diagnostic on stderr).

set -u

REPORT_SH="${RALPH_REPORT_SH:-$HOME/.cursor/skills/ralph-progress/scripts/report.sh}"
TMPDIR_T="$(mktemp -d -t ralph-j47-test.XXXXXX)"
trap 'rm -rf "$TMPDIR_T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

[[ -f "$REPORT_SH" ]] || fail "report.sh not found at $REPORT_SH (set RALPH_REPORT_SH)"
command -v python3 >/dev/null 2>&1 || fail "python3 is required to run this test"
command -v jq      >/dev/null 2>&1 || fail "jq is required to run this test"

# ----- Helper: scaffold one iter dir -----
# args: <project-root> <iter-name> <exit-marker> <runner.log content> [agent.log content]
make_iter() {
  local root="$1" name="$2" marker="$3" runner_log="$4" agent_log="${5:-}"
  local d="$root/.ralph/iterations/$name"
  mkdir -p "$d"
  printf '%s\n' "$runner_log" > "$d/runner.log"
  printf '%s\n' "$marker"     > "$d/exit_marker.txt"
  [[ -n "$agent_log" ]] && printf '%s\n' "$agent_log" > "$d/agent.log"
}

# ----- Helper: write a minimal config.json -----
write_config() {
  local root="$1"
  cat > "$root/.ralph/config.json" <<'EOF'
{
  "project_name": "ralph-j47-fixture",
  "branch": "ralph/20260522-fixture",
  "runner": {"kind": "claude-tmux"},
  "sentinel": {"enabled": true},
  "loop": {
    "hang_timeout_seconds": 1800,
    "hang_max_total_seconds": 5400,
    "hang_productive_window_seconds": 60
  }
}
EOF
}

# ===================================================================
# Fixture 1 — a loop with hangs AND granted extensions
# ===================================================================
FIX1="$TMPDIR_T/fix1"
mkdir -p "$FIX1/.ralph/iterations"
write_config "$FIX1"

# iter-001 — normal iter: no hang, no extension
make_iter "$FIX1" iter-001 RALPH_ITER_OK \
  '[2026-05-22T10:00:00Z] iter-001 normal execution, all gates green'

# iter-005 — legacy-style hang: hang text in agent.log, NO watchdog records
make_iter "$FIX1" iter-005 RALPH_ITER_FAIL \
  '[2026-05-22T11:00:00Z] iter-005 driver notes' \
  '[2026-05-22T11:30:00Z] iter-005 killed by hang_detector — idle timeout reached'

# iter-009 — productivity check FAILED at the first soft ceiling, 0 extensions granted
make_iter "$FIX1" iter-009 RALPH_HANG \
"[2026-05-22T12:00:00Z] iter-009 spawned
[hang-watchdog] iter=9 NOT extended reason=productivity_check_failed growth=312 bytes
[2026-05-22T12:31:00Z] iter-009 RALPH_HANG kill_reason=productivity_check_failed"

# iter-013 — productive iter: 2 extensions granted, finished cleanly
make_iter "$FIX1" iter-013 RALPH_ITER_OK \
"[2026-05-22T13:00:00Z] iter-013 spawned
[hang-watchdog] iter=13 extended limit=1800→3000 extensions_used=1/3 reason=productive growth=3247 bytes
[hang-watchdog] iter=13 extended limit=3000→4200 extensions_used=2/3 reason=productive growth=2891 bytes
[2026-05-22T14:10:00Z] iter-013 RALPH_ITER_OK — all gates green"

# iter-017 — 3 extensions granted then hard-cap kill at 90 min
make_iter "$FIX1" iter-017 RALPH_HANG \
"[2026-05-22T15:00:00Z] iter-017 spawned
[hang-watchdog] iter=17 extended limit=1800→3000 extensions_used=1/3 reason=productive growth=4001 bytes
[hang-watchdog] iter=17 extended limit=3000→4200 extensions_used=2/3 reason=productive growth=3500 bytes
[hang-watchdog] iter=17 extended limit=4200→5400 extensions_used=3/3 reason=productive growth=2200 bytes
[hang-watchdog] iter=17 NOT extended reason=max_total_reached growth=1900 bytes
[2026-05-22T16:30:00Z] iter-017 RALPH_HANG kill_reason=max_total_reached"

JSON1="$TMPDIR_T/fix1.json"
bash "$REPORT_SH" --project-root "$FIX1" --json > "$JSON1" \
  || fail "report.sh --json exited non-zero on fixture 1"

# ----- jq structural checks -----
jq -e '.hangs_detected | length == 3' "$JSON1" >/dev/null \
  || fail "fixture1: expected 3 hangs_detected, got $(jq '.hangs_detected|length' "$JSON1")"
jq -e 'has("extensions_granted_summary")' "$JSON1" >/dev/null \
  || fail "fixture1: extensions_granted_summary missing (should be present — 5 grants)"
jq -e '.extensions_granted_summary.total_extensions_granted == 5' "$JSON1" >/dev/null \
  || fail "fixture1: total_extensions_granted != 5"
jq -e '.extensions_granted_summary.iters_with_extensions | length == 2' "$JSON1" >/dev/null \
  || fail "fixture1: expected 2 iters_with_extensions"
echo "  [1/4] fixture1 jq: 3 hangs + extensions_granted_summary(total=5, 2 iters) — OK"

# ----- Python deep schema check on fixture 1 -----
VALIDATOR="$TMPDIR_T/validate.py"
cat > "$VALIDATOR" <<'PYEOF'
import json, sys

with open(sys.argv[1], encoding="utf-8") as fh:
    r = json.load(fh)

def die(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)

# Top-level shape preserved (legacy keys still there)
for k in ("header", "progress", "hangs_detected", "sentinel_reviews",
          "commits", "attention_items", "schema_version"):
    if k not in r:
        die(f"top-level key `{k}` missing — report shape regressed")

hd = {h["iter"]: h for h in r["hangs_detected"]}
if set(hd) != {5, 9, 17}:
    die(f"hangs_detected iters: expected {{5,9,17}}, got {set(hd)}")

# Every hang entry keeps legacy keys AND carries the 3 new enrichment keys.
for it, h in hd.items():
    for k in ("iter", "killed_at", "last_pane_excerpt",
              "elapsed_sec_at_kill", "extensions_granted", "kill_reason"):
        if k not in h:
            die(f"hang iter-{it}: missing key `{k}`")

# iter-005 — legacy hang, no watchdog records => idle_stall, 0 extensions
if hd[5]["kill_reason"] != "idle_stall":
    die(f"iter-5 kill_reason: expected idle_stall, got {hd[5]['kill_reason']!r}")
if hd[5]["extensions_granted"] != 0:
    die(f"iter-5 extensions_granted: expected 0, got {hd[5]['extensions_granted']}")
if hd[5]["elapsed_sec_at_kill"] != 1800:
    die(f"iter-5 elapsed_sec_at_kill: expected 1800, got {hd[5]['elapsed_sec_at_kill']}")

# iter-009 — denied at the first soft ceiling => productivity_check_failed, 0 ext
if hd[9]["kill_reason"] != "productivity_check_failed":
    die(f"iter-9 kill_reason: expected productivity_check_failed, got {hd[9]['kill_reason']!r}")
if hd[9]["extensions_granted"] != 0:
    die(f"iter-9 extensions_granted: expected 0, got {hd[9]['extensions_granted']}")
if hd[9]["elapsed_sec_at_kill"] != 1860:  # 1800 soft ceiling + 60s productivity window
    die(f"iter-9 elapsed_sec_at_kill: expected 1860, got {hd[9]['elapsed_sec_at_kill']}")

# iter-017 — 3 extensions then the hard cap
if hd[17]["kill_reason"] != "max_total_reached":
    die(f"iter-17 kill_reason: expected max_total_reached, got {hd[17]['kill_reason']!r}")
if hd[17]["extensions_granted"] != 3:
    die(f"iter-17 extensions_granted: expected 3, got {hd[17]['extensions_granted']}")
if hd[17]["elapsed_sec_at_kill"] != 5400:  # HANG_MAX_TOTAL_SEC
    die(f"iter-17 elapsed_sec_at_kill: expected 5400, got {hd[17]['elapsed_sec_at_kill']}")

# extensions_granted_summary — aggregates iters 13 (2 ext) and 17 (3 ext)
es = r["extensions_granted_summary"]
if es["total_extensions_granted"] != 5:
    die(f"total_extensions_granted: expected 5, got {es['total_extensions_granted']}")
iwe = {e["iter"]: e for e in es["iters_with_extensions"]}
if set(iwe) != {13, 17}:
    die(f"iters_with_extensions: expected {{13,17}}, got {set(iwe)}")
for it, e in iwe.items():
    for k in ("iter", "extensions_granted", "final_runtime_sec", "outcome"):
        if k not in e:
            die(f"iters_with_extensions iter-{it}: missing key `{k}`")

# iter-013 — productive, finished OK; no prompt.md => final_runtime_sec = final budget
if iwe[13]["extensions_granted"] != 2:
    die(f"summary iter-13 extensions_granted: expected 2, got {iwe[13]['extensions_granted']}")
if iwe[13]["outcome"] != "RALPH_ITER_OK":
    die(f"summary iter-13 outcome: expected RALPH_ITER_OK, got {iwe[13]['outcome']!r}")
if iwe[13]["final_runtime_sec"] != 4200:
    die(f"summary iter-13 final_runtime_sec: expected 4200, got {iwe[13]['final_runtime_sec']}")

# iter-017 — hung; final_runtime_sec mirrors elapsed_sec_at_kill
if iwe[17]["extensions_granted"] != 3:
    die(f"summary iter-17 extensions_granted: expected 3, got {iwe[17]['extensions_granted']}")
if iwe[17]["outcome"] != "RALPH_HANG":
    die(f"summary iter-17 outcome: expected RALPH_HANG, got {iwe[17]['outcome']!r}")
if iwe[17]["final_runtime_sec"] != 5400:
    die(f"summary iter-17 final_runtime_sec: expected 5400, got {iwe[17]['final_runtime_sec']}")

print("  [2/4] fixture1 schema: hangs enriched + summary aggregates iters 13/17 — OK")
PYEOF
python3 "$VALIDATOR" "$JSON1" || exit 1

# ===================================================================
# Fixture 2 — a loop with NO extensions ever granted (backwards-compat)
# ===================================================================
FIX2="$TMPDIR_T/fix2"
mkdir -p "$FIX2/.ralph/iterations"
write_config "$FIX2"
make_iter "$FIX2" iter-001 RALPH_ITER_OK \
  '[2026-05-22T10:00:00Z] iter-001 normal execution'
make_iter "$FIX2" iter-002 RALPH_ITER_OK \
  '[2026-05-22T10:30:00Z] iter-002 normal execution, committed'

JSON2="$TMPDIR_T/fix2.json"
bash "$REPORT_SH" --project-root "$FIX2" --json > "$JSON2" \
  || fail "report.sh --json exited non-zero on fixture 2"

jq -e 'has("extensions_granted_summary") | not' "$JSON2" >/dev/null \
  || fail "fixture2: extensions_granted_summary present but no extension was granted (must be omitted)"
jq -e '.hangs_detected | length == 0' "$JSON2" >/dev/null \
  || fail "fixture2: expected 0 hangs_detected"
jq -e 'has("hangs_detected")' "$JSON2" >/dev/null \
  || fail "fixture2: hangs_detected key dropped — legacy shape regressed"
echo "  [3/4] fixture2 backwards-compat: extensions_granted_summary omitted — OK"

# ===================================================================
# Human-readable mode — renders an "Extensions granted" section
# ===================================================================
HUMAN_OUT="$(bash "$REPORT_SH" --project-root "$FIX1" 2>/dev/null)" \
  || fail "report.sh (human mode) exited non-zero"
if ! printf '%s\n' "$HUMAN_OUT" | grep -qF 'Extensions granted'; then
  fail "human-readable mode did not render an 'Extensions granted' section"
fi
if ! printf '%s\n' "$HUMAN_OUT" | grep -qF 'Total smart-extensions granted this loop: 5'; then
  fail "human-readable mode did not render the correct extension total"
fi
if ! printf '%s\n' "$HUMAN_OUT" | grep -qF 'kill_reason=max_total_reached'; then
  fail "human-readable mode did not render the enriched hang kill_reason"
fi
# Fixture 2 (no extensions) must NOT render the section.
HUMAN_OUT2="$(bash "$REPORT_SH" --project-root "$FIX2" 2>/dev/null)" \
  || fail "report.sh (human mode) exited non-zero on fixture 2"
if printf '%s\n' "$HUMAN_OUT2" | grep -qF 'Extensions granted'; then
  fail "human-readable mode rendered 'Extensions granted' for a loop with no extensions"
fi
echo "  [4/4] human-readable: 'Extensions granted' section gated on total > 0 — OK"

echo "PASS: test_report_extensions.sh — all assertions green"
