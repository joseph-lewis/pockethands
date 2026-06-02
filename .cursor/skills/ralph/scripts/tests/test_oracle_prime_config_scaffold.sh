#!/usr/bin/env bash
# Script test for Oracle Prime PRD T3 — "Prime resolution + failover config scaffold".
#
# Asserts:
#   1. oracle_prime.profile_name resolves per §4.5 (prime → oracle → worker → active)
#      across the full chain, driven through the real ralph_init.sh stamping path.
#   2. All THREE tiers (runner, oracle, oracle_prime) carry an explicit
#      `fallback_models` key, empty list by default.
#   3. BOTH config sources carry the full oracle_prime block: the global
#      template (config.json.tmpl) AND a freshly-generated per-project config.
#   4. The -high/extended-thinking guidance (§4.8.2) is reflected: the default
#      primary Prime profile is the plain name (null/active), never a `-high` variant,
#      and no tier bakes a `-high` primary into its defaults.
#
# Pure local script test — no network, no MCP. Drives the real init in temp dirs.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RALPH_SCRIPTS="$(cd "$SCRIPT_DIR/.." && pwd)"
RALPH_SKILL_DIR="$(cd "$RALPH_SCRIPTS/.." && pwd)"
INIT_SH="$RALPH_SCRIPTS/ralph_init.sh"
TMPL="$RALPH_SKILL_DIR/templates/config.json.tmpl"

PASS=0
FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ok   - %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL - %s\n' "$1"; }

WORK="$(mktemp -d -t ralph-oracleprime-test-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# --- helper: spin up a throwaway git project + run init with given overrides ---
# usage: run_init <scenario> [--oracle-model-override X] [--oracle-prime-model-override Y] ...
# Always uses --runner-kind openhands-conversation and --model-override (worker) WK
# unless overridden. Echoes the path to the generated .ralph/config.json.
run_init() {
  local scen="$1"; shift
  local proj="$WORK/$scen"
  mkdir -p "$proj"
  ( cd "$proj"
    git init -q
    git config user.email ralph@local
    git config user.name ralph
    printf '# PRD\n\n- [ ] T1 sample task one\n- [ ] T2 sample task two\n' > prd.md
    git add -A
    git commit -q -m init
  )
  bash "$INIT_SH" \
    --project-root "$proj" \
    --prd "$proj/prd.md" \
    --branch "ralph/oracle-prime-test" \
    --runner-kind openhands-conversation \
    "$@" >/dev/null 2>&1
  echo "$proj/.ralph/config.json"
}

# --- JSON field reader (python3) ---
jget() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))
keys=sys.argv[2].split(".")
for k in keys:
    d = d[k]
print(json.dumps(d))' "$1" "$2"; }

echo "== Scenario chain (§4.5 prime → oracle → worker → active) =="

# S1: all three set → prime wins
CFG="$(run_init s1 --model-override WK --oracle-model-override OR --oracle-prime-model-override PR)"
[[ "$(jget "$CFG" oracle_prime.profile_name)" == '"PR"' ]] \
  && ok "S1 all set → prime profile 'PR'" || bad "S1 expected 'PR', got $(jget "$CFG" oracle_prime.profile_name)"

# S2: prime unset, oracle set → falls back to oracle
CFG="$(run_init s2 --model-override WK --oracle-model-override OR)"
[[ "$(jget "$CFG" oracle_prime.profile_name)" == '"OR"' ]] \
  && ok "S2 prime unset → falls back to oracle 'OR'" || bad "S2 expected 'OR', got $(jget "$CFG" oracle_prime.profile_name)"

# S3: prime + oracle unset, worker set → falls back to worker
CFG="$(run_init s3 --model-override WK)"
[[ "$(jget "$CFG" oracle_prime.profile_name)" == '"WK"' ]] \
  && ok "S3 prime+oracle unset → falls back to worker 'WK'" || bad "S3 expected 'WK', got $(jget "$CFG" oracle_prime.profile_name)"

# S4: nothing set → active (empty string = server-side active profile)
CFG="$(run_init s4)"
[[ "$(jget "$CFG" oracle_prime.profile_name)" == '""' ]] \
  && ok "S4 nothing set → active (empty)" || bad "S4 expected '', got $(jget "$CFG" oracle_prime.profile_name)"

echo "== Generated config carries the full block + all three fallback_models keys =="
CFG="$(run_init keys --model-override WK)"
for k in oracle_prime.enabled oracle_prime.spiral_threshold oracle_prime.loop_fail_limit \
         oracle_prime.prime_max_rounds oracle_prime.profile_name oracle_prime.fallback_models \
         runner.fallback_models oracle.fallback_models; do
  if jget "$CFG" "$k" >/dev/null 2>&1; then ok "generated config has $k"; else bad "generated config MISSING $k"; fi
done

# fallback_models empty list by default on all three tiers
for tier in runner oracle oracle_prime; do
  if [[ "$(jget "$CFG" "$tier.fallback_models")" == '[]' ]]; then
    ok "$tier.fallback_models is empty list by default"
  else
    bad "$tier.fallback_models not empty: $(jget "$CFG" "$tier.fallback_models")"
  fi
done

# oracle_prime numeric defaults per §6
[[ "$(jget "$CFG" oracle_prime.enabled)" == 'true' ]] && ok "oracle_prime.enabled defaults true" || bad "oracle_prime.enabled not true"
[[ "$(jget "$CFG" oracle_prime.spiral_threshold)" == '3' ]] && ok "spiral_threshold default 3" || bad "spiral_threshold not 3"
[[ "$(jget "$CFG" oracle_prime.loop_fail_limit)" == '3' ]] && ok "loop_fail_limit default 3" || bad "loop_fail_limit not 3"
[[ "$(jget "$CFG" oracle_prime.prime_max_rounds)" == '12' ]] && ok "prime_max_rounds default 12" || bad "prime_max_rounds not 12"

echo "== Template (global config source) carries the full block =="
# Substitute placeholders so the template parses as JSON, then assert the block.
TMPL_JSON="$WORK/tmpl.json"
python3 - "$TMPL" "$TMPL_JSON" <<'PY'
import sys, re
tmpl = open(sys.argv[1]).read()
for k in ("PROJECT_NAME","PROJECT_ROOT","STACK","BRANCH","TEST_CMD","LINT_CMD","BUILD_CMD","CREATED_AT"):
    tmpl = tmpl.replace("{{%s}}" % k, "x")
open(sys.argv[2], "w").write(tmpl)
PY
for k in oracle_prime.enabled oracle_prime.spiral_threshold oracle_prime.loop_fail_limit \
         oracle_prime.prime_max_rounds oracle_prime.profile_name oracle_prime.fallback_models \
         runner.fallback_models oracle.fallback_models; do
  if jget "$TMPL_JSON" "$k" >/dev/null 2>&1; then ok "template has $k"; else bad "template MISSING $k"; fi
done
# Template default profile_name is null (inherit), NOT a concrete -high variant.
[[ "$(jget "$TMPL_JSON" oracle_prime.profile_name)" == 'null' ]] \
  && ok "template oracle_prime.profile_name defaults null (inherit)" \
  || bad "template oracle_prime.profile_name not null: $(jget "$TMPL_JSON" oracle_prime.profile_name)"
for tier in runner oracle oracle_prime; do
  [[ "$(jget "$TMPL_JSON" "$tier.fallback_models")" == '[]' ]] \
    && ok "template $tier.fallback_models empty by default" \
    || bad "template $tier.fallback_models not empty"
done

echo "== §4.8.2 -high guidance: no default bakes a -high primary =="
# No resolved profile_name nor any default fallback entry contains '-high'.
if python3 -c '
import json,sys
for p in sys.argv[1:]:
    d=json.load(open(p))
    blob=json.dumps({k:d.get(k) for k in ("runner","oracle","oracle_prime")})
    # only inspect the actual value fields, not the _comment guidance strings
    vals=[]
    for tier in ("runner","oracle","oracle_prime"):
        t=d.get(tier,{})
        vals.append(str(t.get("profile_name","")))
        vals.extend(map(str, t.get("fallback_models",[]) or []))
    if any("-high" in v for v in vals):
        print("FOUND -high in default values of", p); sys.exit(1)
sys.exit(0)
' "$CFG" "$TMPL_JSON"; then
  ok "no -high baked into default profile_name / fallback_models values"
else
  bad "a -high variant is baked into a default value"
fi

echo
echo "==> PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]] || exit 1
echo "ALL OK"
