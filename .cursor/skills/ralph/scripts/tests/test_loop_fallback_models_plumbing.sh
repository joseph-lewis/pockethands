#!/usr/bin/env bash
# Script test for Oracle Prime PRD T6c — driver-side `fallback_models` plumbing
# (§4.8.2 Part C). The runner's retry/failover engine is unit-tested in
# test_runner_retry_failover.py; THIS test covers the bash driver that feeds it.
#
# Mechanism: source _loop_inner.sh as a library (RALPH_LOOP_INNER_LIB=1) and
# drive the PURE plumbing functions (fallback_models_csv, iter_fallback_csv)
# directly — no loop body, no runner, no network. Plus static assertions that the
# runner dispatch passes --fallback-models and the runner accepts it.
#
# Asserts:
#   1. fallback_models_csv converts a JSON array → CSV (order preserved).
#   2. Empty array / missing key / null / non-array → "" (no flag value).
#   3. Blank elements are dropped.
#   4. iter_fallback_csv picks the WORKER tier (runner.fallback_models) on a
#      normal iter and the PRIME tier (oracle_prime.fallback_models) on a rescue
#      iter (PRIME_ITER_REASON set).
#   5. The driver dispatch passes --fallback-models to BOTH python runner spawns.
#   6. ralph_runner.py accepts --fallback-models.
#   7. bash -n clean on _loop_inner.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
LOOP_INNER="$RALPH_SCRIPTS/_loop_inner.sh"
RUNNER_PY="$RALPH_SCRIPTS/ralph_runner.py"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

# --- bash -n gate ------------------------------------------------------------
if bash -n "$LOOP_INNER"; then ok "bash -n clean on _loop_inner.sh"; else bad "bash -n failed on _loop_inner.sh"; fi

# --- source the driver as a library -----------------------------------------
CONFIG="/dev/null"
# shellcheck source=/dev/null
RALPH_LOOP_INNER_LIB=1 source "$LOOP_INNER"
set +e   # _common.sh enables errexit; we call functions that may return non-zero

type fallback_models_csv >/dev/null 2>&1 && ok "fallback_models_csv defined" || bad "fallback_models_csv missing"
type iter_fallback_csv   >/dev/null 2>&1 && ok "iter_fallback_csv defined"   || bad "iter_fallback_csv missing"

mk_cfg() { local f; f="$(mktemp -t ralph-OpenHandApp-iter010-cfg.XXXXXX)"; printf '%s' "$1" >"$f"; echo "$f"; }

# --- 1. array → CSV, order preserved ----------------------------------------
CFG="$(mk_cfg '{"runner":{"fallback_models":["cp/claude-sonnet-4-6","cp/haiku"]}}')"
got="$(fallback_models_csv "$CFG" runner.fallback_models)"
[[ "$got" == "cp/claude-sonnet-4-6,cp/haiku" ]] && ok "array → CSV, order preserved" || bad "CSV wrong: '$got'"

# --- 2. empty / missing / null / non-array → "" -----------------------------
CFG="$(mk_cfg '{"runner":{"fallback_models":[]}}')"
[[ -z "$(fallback_models_csv "$CFG" runner.fallback_models)" ]] && ok "empty array → ''" || bad "empty array not ''"
CFG="$(mk_cfg '{"runner":{}}')"
[[ -z "$(fallback_models_csv "$CFG" runner.fallback_models)" ]] && ok "missing key → ''" || bad "missing key not ''"
CFG="$(mk_cfg '{"runner":{"fallback_models":null}}')"
[[ -z "$(fallback_models_csv "$CFG" runner.fallback_models)" ]] && ok "null → ''" || bad "null not ''"
CFG="$(mk_cfg '{"runner":{"fallback_models":"oops"}}')"
[[ -z "$(fallback_models_csv "$CFG" runner.fallback_models)" ]] && ok "non-array → ''" || bad "non-array not ''"
[[ -z "$(fallback_models_csv /nonexistent/path runner.fallback_models)" ]] && ok "missing file → ''" || bad "missing file not ''"

# --- 3. blank elements dropped ----------------------------------------------
CFG="$(mk_cfg '{"runner":{"fallback_models":["cp/a","","  ","cp/b"]}}')"
got="$(fallback_models_csv "$CFG" runner.fallback_models)"
[[ "$got" == "cp/a,cp/b" ]] && ok "blank elements dropped" || bad "blanks not dropped: '$got'"

# --- 4. iter_fallback_csv picks the right tier ------------------------------
CONFIG="$(mk_cfg '{
  "runner":{"fallback_models":["cp/worker-sib"]},
  "oracle_prime":{"fallback_models":["cp/prime-sib"]}
}')"
PRIME_ITER_REASON=""
[[ "$(iter_fallback_csv)" == "cp/worker-sib" ]] && ok "normal iter → WORKER tier siblings" || bad "normal iter tier wrong: $(iter_fallback_csv)"
PRIME_ITER_REASON="stuck on T99"
[[ "$(iter_fallback_csv)" == "cp/prime-sib" ]] && ok "rescue iter → PRIME tier siblings" || bad "rescue iter tier wrong: $(iter_fallback_csv)"
PRIME_ITER_REASON=""

# --- 5. dispatch passes --fallback-models to BOTH python spawns -------------
# The python) case and the default *) case both spawn ralph_runner.py; both must
# carry --fallback-models "$fallback_csv".
spawn_count="$(grep -c -- '--fallback-models "\$fallback_csv"' "$LOOP_INNER")"
[[ "$spawn_count" -ge 2 ]] && ok "dispatch passes --fallback-models to both python spawns ($spawn_count)" \
  || bad "expected >=2 --fallback-models dispatch sites, found $spawn_count"
grep -q 'fallback_csv="\$(iter_fallback_csv)"' "$LOOP_INNER" \
  && ok "fallback_csv computed via iter_fallback_csv before dispatch" \
  || bad "fallback_csv not computed from iter_fallback_csv"

# --- 6. runner accepts --fallback-models ------------------------------------
grep -q -- '--fallback-models' "$RUNNER_PY" \
  && ok "ralph_runner.py declares --fallback-models" || bad "ralph_runner.py missing --fallback-models"
# argparse actually accepts it (no SystemExit on unknown-arg).
python3 "$RUNNER_PY" --help 2>&1 | grep -q -- '--fallback-models' \
  && ok "ralph_runner.py --help lists --fallback-models" || bad "--fallback-models not in --help"

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
