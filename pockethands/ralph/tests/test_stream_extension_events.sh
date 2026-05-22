#!/usr/bin/env bash
# test_stream_extension_events.sh — unit test for T-RP-J4.6.
#
# Verifies the `extension` event emitter added to the upstream Ralph skill script
# `~/.cursor/skills/ralph-stream/scripts/stream.sh` (PRD §7.5 / §4.1).
#
# The skill script itself lives outside this repo (it is copied to the WSL server by
# `install_ralph_bin.sh`, T-RP-J2). This test pins its observable contract so a future
# edit that breaks the smart-extension stream surface is caught immediately.
#
# What it asserts, via `stream.sh --json-events --once` fed a fixture runner.log:
#   1. Exactly 4 `extension` events emitted for 3 granted + 1 denied "[hang-watchdog]" records.
#   2. Granted events carry decision/iter/extensions_used/max_extensions/new_total_limit_sec/
#      log_growth_bytes/reason; denied events carry decision/iter/reason/log_growth_bytes.
#   3. ZERO `lines` events, and no emitted line contains the literal "[hang-watchdog]"
#      (the matched record is consumed by the `extension` event, never re-surfaced).
#   4. Non-watchdog noise lines in runner.log produce no events.
#   5. Human-readable `--once` mode emits one 📈/💀 line per record.
#
# Override the script location with RALPH_STREAM_SH if it is not at the default path.
# Exit 0 = all assertions pass; non-zero = failure (with a diagnostic on stderr).

set -u

STREAM_SH="${RALPH_STREAM_SH:-$HOME/.cursor/skills/ralph-stream/scripts/stream.sh}"
TMPDIR_T="$(mktemp -d -t ralph-j46-test.XXXXXX)"
trap 'rm -rf "$TMPDIR_T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

[[ -f "$STREAM_SH" ]] || fail "stream.sh not found at $STREAM_SH (set RALPH_STREAM_SH)"
command -v python3 >/dev/null 2>&1 || fail "python3 is required to run this test"

# ----- Fixture runner.log: 3 granted + 1 denied watchdog records, plus noise -----
FIXTURE="$TMPDIR_T/runner.log"
cat > "$FIXTURE" <<'EOF'
[2026-05-22T18:00:00Z] iter-013 spawned session ralph-iter-013-142857
[2026-05-22T18:30:00Z] iter-013 still running, watchdog soft ceiling reached
[hang-watchdog] iter=13 extended limit=1800→3000 extensions_used=1/3 reason=productive growth=3247 bytes
[2026-05-22T18:31:00Z] iter-013 continuing
[hang-watchdog] iter=13 extended limit=3000→4200 extensions_used=2/3 reason=productive growth=2891 bytes
[hang-watchdog] iter=13 extended limit=4200→5400 extensions_used=3/3 reason=productive growth=1455 bytes
[2026-05-22T19:25:00Z] iter-013 productivity window opened
[hang-watchdog] iter=13 NOT extended reason=productivity_check_failed growth=312 bytes
[2026-05-22T19:26:00Z] iter-013 RALPH_HANG kill_reason=productivity_check_failed
EOF

# ----- Validator (its own file so the JSON output reaches it as an argv path, not stdin —
#       a `python3 - <<HEREDOC` form would consume the heredoc as the program) -----
VALIDATOR="$TMPDIR_T/validate.py"
cat > "$VALIDATOR" <<'PYEOF'
import json, sys

with open(sys.argv[1], encoding="utf-8") as fh:
    lines = [l for l in fh.read().splitlines() if l.strip()]

def die(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)

events = []
for raw in lines:
    try:
        events.append(json.loads(raw))
    except json.JSONDecodeError as e:
        die(f"non-JSON output line: {raw!r} ({e})")

ext = [e for e in events if e.get("event") == "extension"]
if len(ext) != 4:
    die(f"expected exactly 4 extension events, got {len(ext)}: {events}")
if any(e.get("event") == "lines" for e in events):
    die("a `lines` event was emitted in --once mode (expected none)")
if any("[hang-watchdog]" in raw for raw in lines):
    die("a matched [hang-watchdog] record leaked into the emitted output")

granted = [e for e in ext if e.get("decision") == "granted"]
denied = [e for e in ext if e.get("decision") == "denied"]
if len(granted) != 3:
    die(f"expected 3 granted events, got {len(granted)}")
if len(denied) != 1:
    die(f"expected 1 denied event, got {len(denied)}")

# Granted #1 — full field check
expected_g1 = {
    "event": "extension", "iter": 13, "decision": "granted",
    "extensions_used": 1, "max_extensions": 3, "new_total_limit_sec": 3000,
    "log_growth_bytes": 3247, "reason": "productive",
}
for k, v in expected_g1.items():
    if granted[0].get(k) != v:
        die(f"granted#1 field {k}: expected {v!r}, got {granted[0].get(k)!r}")
if "at" not in granted[0]:
    die("granted#1 missing `at` timestamp")

# Granted #2 / #3 — progression of the extension budget
if granted[1].get("extensions_used") != 2 or granted[1].get("new_total_limit_sec") != 4200:
    die(f"granted#2 wrong: {granted[1]}")
if granted[2].get("extensions_used") != 3 or granted[2].get("new_total_limit_sec") != 5400:
    die(f"granted#3 wrong: {granted[2]}")

# Denied — must NOT carry the granted-only fields
expected_d = {
    "event": "extension", "iter": 13, "decision": "denied",
    "reason": "productivity_check_failed", "log_growth_bytes": 312,
}
for k, v in expected_d.items():
    if denied[0].get(k) != v:
        die(f"denied field {k}: expected {v!r}, got {denied[0].get(k)!r}")
for k in ("new_total_limit_sec", "extensions_used", "max_extensions"):
    if k in denied[0]:
        die(f"denied event should not carry granted-only field `{k}`")

print("  [1/3] json-events --once: 4 extension events, 0 lines events — OK")
PYEOF

# ----- 1) JSON-events mode -----
JSON_OUT_FILE="$TMPDIR_T/json.out"
bash "$STREAM_SH" --json-events --once < "$FIXTURE" > "$JSON_OUT_FILE" \
  || fail "stream.sh --json-events --once exited non-zero"
python3 "$VALIDATOR" "$JSON_OUT_FILE" || exit 1

# ----- 2) No watchdog records => no events -----
NOISE_FIXTURE="$TMPDIR_T/noise.log"
printf '%s\n' '[2026-05-22T18:00:00Z] iter-013 normal log line' 'another plain line' > "$NOISE_FIXTURE"
NOISE_OUT="$(bash "$STREAM_SH" --json-events --once < "$NOISE_FIXTURE")" \
  || fail "stream.sh --json-events --once exited non-zero on noise input"
if [[ -n "${NOISE_OUT//[[:space:]]/}" ]]; then
  fail "non-watchdog input produced output: $NOISE_OUT"
fi
echo "  [2/3] noise-only runner.log: 0 events — OK"

# ----- 3) Human-readable --once mode -----
HUMAN_OUT="$(bash "$STREAM_SH" --once < "$FIXTURE")" \
  || fail "stream.sh --once (human mode) exited non-zero"
HUMAN_COUNT="$(printf '%s\n' "$HUMAN_OUT" | grep -cE '📈|💀' || true)"
if [[ "$HUMAN_COUNT" -ne 4 ]]; then
  fail "human-readable --once: expected 4 📈/💀 lines, got $HUMAN_COUNT"
fi
if printf '%s\n' "$HUMAN_OUT" | grep -qF '[hang-watchdog]'; then
  fail "human-readable --once leaked a raw [hang-watchdog] line"
fi
echo "  [3/3] human-readable --once: 4 inline 📈/💀 lines — OK"

echo "PASS: test_stream_extension_events.sh — all assertions green"
