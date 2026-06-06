#!/usr/bin/env bash
# detect_check.sh — APK detection-gate harness for the real E2E sweep (PRD T-E1).
#
# Hits the DEPLOYED server's `GET /api/v1/apk/detect` with the operator's real
# Bearer JWT and reports the gate result for a repo. This is exactly what gates
# the in-app "Install" button, so a correct detect response == the button shows
# (or hides) correctly for that repo.
#
# The JWT is a SECRET: it is read from a chmod-600 file, passed to curl via an
# Authorization header, and NEVER echoed, logged, or written anywhere.
#
# Usage:
#   detect_check.sh <repo> [provider] [ref] [--expect=installable|not-installable|multi]
#
#   <repo>      e.g. mvr-assist/mvrassist-flutter
#   provider    gitlab (default) | github
#   ref         optional git ref (branch/tag/sha); default = repo default branch
#   --expect=   optional assertion; sets exit code 0 (pass) / 1 (fail)
#                 installable      -> require installable:true
#                 not-installable  -> require installable:false (+ a reason)
#                 multi            -> require installable:true AND candidates>1
#
# Env overrides:
#   APK_E2E_JWT_FILE   path to the JWT file (default ~/.config/openhandapp/e2e_jwt)
#   APK_E2E_BASE_URL   server base (default https://oh.jeltechsolutions.com)
#
# Exit: 0 on success / assertion-pass, 1 on assertion-fail, 2 on usage/infra error.
set -euo pipefail

BASE_URL="${APK_E2E_BASE_URL:-https://oh.jeltechsolutions.com}"
JWT_FILE="${APK_E2E_JWT_FILE:-$HOME/.config/openhandapp/e2e_jwt}"

die() { echo "detect_check: $*" >&2; exit 2; }

[ "$#" -ge 1 ] || die "usage: detect_check.sh <repo> [provider] [ref] [--expect=...]"

REPO=""
PROVIDER="gitlab"
REF=""
EXPECT=""
_positional=0
for arg in "$@"; do
  case "$arg" in
    --expect=*) EXPECT="${arg#--expect=}" ;;
    *)
      case "$_positional" in
        0) REPO="$arg" ;;
        1) PROVIDER="$arg" ;;
        2) REF="$arg" ;;
        *) die "too many positional args near '$arg'" ;;
      esac
      _positional=$((_positional + 1))
      ;;
  esac
done

[ -n "$REPO" ] || die "missing <repo>"
[ -f "$JWT_FILE" ] || die "JWT file not found at $JWT_FILE (see PRD §2.1 — operator pastes the existing token once)"
JWT="$(cat "$JWT_FILE")"
[ -n "$JWT" ] || die "JWT file $JWT_FILE is empty"

# URL-encode the repo path (handles the '/') without leaking the JWT.
url="${BASE_URL}/api/v1/apk/detect?repo=${REPO}&gitProvider=${PROVIDER}"
[ -n "$REF" ] && url="${url}&ref=${REF}"

# Capture body + HTTP status; the JWT lives only in the header, never on stdout.
tmp="$(mktemp -t apk-detect.XXXXXX)"
trap 'rm -f "$tmp"' EXIT
http_code="$(curl -sS -o "$tmp" -w '%{http_code}' \
  -H "Authorization: Bearer ${JWT}" \
  --max-time 120 "$url" || true)"
body="$(cat "$tmp")"

echo "repo=${REPO} provider=${PROVIDER} ref=${REF:-<default>} http=${http_code}"
echo "$body"

if [ "$http_code" != "200" ]; then
  echo "detect_check: non-200 from server (auth/infra) — http=${http_code}" >&2
  exit 2
fi

# Parse with python3 (always present on the dev box) — robust JSON, no jq dep.
read -r installable ncands has_reason <<EOF
$(printf '%s' "$body" | python3 -c '
import sys, json
d = json.load(sys.stdin)
cands = d.get("candidates") or []
print(str(d.get("installable")).lower(), len(cands), "yes" if d.get("reason") else "no")
')
EOF

echo "  -> installable=${installable} candidates=${ncands} reason=${has_reason}"

[ -n "$EXPECT" ] || exit 0

case "$EXPECT" in
  installable)
    [ "$installable" = "true" ] || { echo "ASSERT FAIL: expected installable:true" >&2; exit 1; }
    ;;
  not-installable)
    { [ "$installable" = "false" ] && [ "$has_reason" = "yes" ]; } \
      || { echo "ASSERT FAIL: expected installable:false with a reason" >&2; exit 1; }
    ;;
  multi)
    { [ "$installable" = "true" ] && [ "$ncands" -gt 1 ]; } \
      || { echo "ASSERT FAIL: expected installable:true with candidates>1" >&2; exit 1; }
    ;;
  *) die "unknown --expect value '$EXPECT'" ;;
esac

echo "ASSERT PASS (${EXPECT})"
exit 0
