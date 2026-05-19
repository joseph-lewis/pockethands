#!/usr/bin/env bash
# ralph_endpoint.sh — show or switch the runner endpoint for a Ralph project.
#
# Usage:
#   ralph_endpoint.sh                                   # show current endpoint + presets
#   ralph_endpoint.sh --use <preset>                    # switch to a named preset
#   ralph_endpoint.sh --use ai2                         # most common: AI2 PTY bridge
#   ralph_endpoint.sh --use 9router-local               # local 9router (Mac must be awake)
#   ralph_endpoint.sh --use 9router-tunnel              # 9router via Cloudflare tunnel
#   ralph_endpoint.sh --custom <url> --model <name>     # any other OpenAI-compatible endpoint
#   ralph_endpoint.sh --test                            # PING the currently-configured endpoint
#
# Reads/writes `.ralph/config.json` in the project root. Does NOT touch the
# RALPH_API_KEY env var — you set that yourself before running ralph_run.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROJECT_ROOT=""
USE_PRESET=""
CUSTOM_ENDPOINT=""
CUSTOM_MODEL=""
DO_TEST=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root) PROJECT_ROOT="$2"; shift 2 ;;
    --use)          USE_PRESET="$2"; shift 2 ;;
    --custom)       CUSTOM_ENDPOINT="$2"; shift 2 ;;
    --model)        CUSTOM_MODEL="$2"; shift 2 ;;
    --test)         DO_TEST=1; shift ;;
    -h|--help)      sed -n '2,15p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)              die "Unknown flag: $1" ;;
  esac
done

PROJECT_ROOT="$(resolve_project_root "$PROJECT_ROOT")"
require_ralph_initialized "$PROJECT_ROOT"
cd "$PROJECT_ROOT"
CONFIG=".ralph/config.json"

show_current() {
  local preset endpoint model api_key_env
  preset="$(json_get "$CONFIG" runner.preset)"
  endpoint="$(json_get "$CONFIG" runner.endpoint)"
  model="$(json_get "$CONFIG" runner.model)"
  api_key_env="$(json_get "$CONFIG" runner.api_key_env)"
  [[ -z "$api_key_env" || "$api_key_env" == "null" ]] && api_key_env="RALPH_API_KEY"
  local api_key_set="(not set)"
  local _key_val="${!api_key_env:-}"
  [[ -n "$_key_val" ]] && api_key_set="(set, ${#_key_val} chars)"

  echo "============== Ralph Runner Endpoint =============="
  echo "  Project:       $(json_get "$CONFIG" project_name)"
  echo "  Current preset: ${preset:-custom}"
  echo "  Endpoint:      $endpoint"
  echo "  Model:         $model"
  echo "  API key env:   $api_key_env   $api_key_set"
  echo ""
  echo "Available presets (switch with --use <name>):"
  python3 - "$CONFIG" <<'PYEOF'
import json, sys
cfg = json.load(open(sys.argv[1]))
presets = cfg.get("runner", {}).get("_presets", {})
for name, p in presets.items():
    print(f"  {name:18s} → {p['endpoint']:50s} model={p['model']}")
    note = p.get('note')
    if note:
        print(f"  {' ':18s}   {note}")
PYEOF
  echo ""
  echo "Switch:  bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh --use <preset>"
  echo "Custom:  bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh --custom <url> --model <name>"
  echo "Test:    bash ~/.cursor/skills/ralph/scripts/ralph_endpoint.sh --test"
}

apply_preset() {
  local preset="$1"
  local p_endpoint p_model
  p_endpoint="$(python3 -c "
import json
cfg=json.load(open('$CONFIG'))
p=cfg.get('runner',{}).get('_presets',{}).get('$preset')
if not p: raise SystemExit(2)
print(p['endpoint'])
")" || die "Unknown preset: $preset"
  p_model="$(python3 -c "
import json
cfg=json.load(open('$CONFIG'))
print(cfg['runner']['_presets']['$preset']['model'])
")"

  json_set "$CONFIG" "runner.preset"    "\"$preset\""
  json_set "$CONFIG" "runner.endpoint"  "\"$p_endpoint\""
  json_set "$CONFIG" "runner.model"     "\"$p_model\""
  # Also bump loop.default_model + loop.oracle_model so the runner's actual model matches.
  json_set "$CONFIG" "loop.default_model" "\"$p_model\""
  json_set "$CONFIG" "loop.oracle_model"  "\"$p_model\""
  say "Switched to preset: $preset"
  say "  Endpoint: $p_endpoint"
  say "  Model:    $p_model"
}

apply_custom() {
  local url="$1"
  local model="$2"
  json_set "$CONFIG" "runner.preset"    "\"custom\""
  json_set "$CONFIG" "runner.endpoint"  "\"$url\""
  json_set "$CONFIG" "runner.model"     "\"$model\""
  json_set "$CONFIG" "loop.default_model" "\"$model\""
  json_set "$CONFIG" "loop.oracle_model"  "\"$model\""
  say "Switched to custom endpoint"
  say "  Endpoint: $url"
  say "  Model:    $model"
}

test_endpoint() {
  local endpoint model api_key_env api_key
  endpoint="$(json_get "$CONFIG" runner.endpoint)"
  model="$(json_get "$CONFIG" runner.model)"
  api_key_env="$(json_get "$CONFIG" runner.api_key_env)"
  [[ -z "$api_key_env" || "$api_key_env" == "null" ]] && api_key_env="RALPH_API_KEY"
  api_key="${!api_key_env:-}"
  [[ -z "$api_key" ]] && api_key="${RALPH_API_KEY:-}"
  [[ -n "$api_key" ]] || die "No API key (env var $api_key_env or RALPH_API_KEY)"

  say "Testing $endpoint with model $model..."
  local insecure_flag=""
  if [[ "$endpoint" == *"localhost"* || "$endpoint" == *"127.0.0.1"* ]]; then
    insecure_flag="-k"
  fi
  local resp
  resp="$(curl -s $insecure_flag --max-time 30 \
    -H "Authorization: Bearer $api_key" \
    -H "Content-Type: application/json" \
    -X POST "$endpoint/chat/completions" \
    -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply exactly: PONG\"}],\"max_tokens\":10,\"stream\":false}")"
  if echo "$resp" | python3 -c "import json,sys; d=json.load(sys.stdin); c=d['choices'][0]['message']['content']; sys.exit(0 if 'PONG' in c.upper() else 1)" 2>/dev/null; then
    say "✓ Endpoint responded with PONG. Model: $model. Ready for Ralph."
  else
    warn "✗ Endpoint test failed. Raw response:"
    echo "$resp" | head -c 800
    echo ""
    return 1
  fi
}

# --- Dispatch ---
if [[ $DO_TEST -eq 1 && -z "$USE_PRESET" && -z "$CUSTOM_ENDPOINT" ]]; then
  test_endpoint
  exit $?
fi

if [[ -n "$USE_PRESET" ]]; then
  apply_preset "$USE_PRESET"
  if [[ $DO_TEST -eq 1 ]]; then test_endpoint; fi
elif [[ -n "$CUSTOM_ENDPOINT" ]]; then
  [[ -n "$CUSTOM_MODEL" ]] || die "--custom requires --model <name>"
  apply_custom "$CUSTOM_ENDPOINT" "$CUSTOM_MODEL"
  if [[ $DO_TEST -eq 1 ]]; then test_endpoint; fi
else
  show_current
fi
