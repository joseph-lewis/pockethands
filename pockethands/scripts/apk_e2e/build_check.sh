#!/usr/bin/env bash
# build_check.sh — APK cloud-build → fetch → install → launch harness (PRD T-E2/T-E3).
#
# Drives the SAME deployed server + native paths the in-app Install button uses,
# end-to-end, so a green run is genuine proof (not a mock):
#
#   POST /api/v1/apk/build              -> {buildId}
#   GET  /api/v1/apk/build/:id/result   -> poll until status ok|error
#   GET  /api/v1/apk/build/:id/apk      -> the signed .apk (streamed)
#   aapt dump badging <apk>             -> package / versionName / versionCode
#   adb -s <serial> install -r <apk>    -> install on the emulator (no OS dialog)
#   monkey -p <pkg> ... LAUNCHER 1      -> launch
#   adb logcat -b crash -d              -> confirm clean launch OR capture crash
#
# The JWT is a SECRET: read from a chmod-600 file, passed only via the
# Authorization header, NEVER echoed/logged/committed.
#
# Usage:
#   build_check.sh <repo> [provider] [ref] [moduleDir] [--no-install] [--out=DIR]
#
#   <repo>      e.g. mvr-assist/mvrassist-flutter
#   provider    gitlab (default) | github
#   ref         optional git ref (branch/tag/sha); default = repo default branch
#   moduleDir   optional subdir of the app module (for monorepos / subdir apps)
#   --no-install  build + fetch + aapt only; skip adb install/launch
#   --out=DIR     where to write the apk + logs (default: a mktemp dir; printed)
#
# Env overrides:
#   APK_E2E_JWT_FILE   path to the JWT file (default ~/.config/openhandapp/e2e_jwt)
#   APK_E2E_BASE_URL   server base (default https://oh.jeltechsolutions.com)
#   APK_E2E_SERIAL     adb serial (default emulator-5554)
#   APK_E2E_BUILD_TIMEOUT  max seconds to wait for a terminal result (default 900)
#   APK_E2E_POLL_INTERVAL  seconds between result polls (default 6)
#   ANDROID_SDK_ROOT / ANDROID_HOME  Android SDK (for aapt); auto-detected if unset
#
# Exit: 0 = build ok + (install/launch ok unless --no-install) ; 1 = build error
#       or install/launch failure ; 2 = usage/infra error.
set -euo pipefail

BASE_URL="${APK_E2E_BASE_URL:-https://oh.jeltechsolutions.com}"
JWT_FILE="${APK_E2E_JWT_FILE:-$HOME/.config/openhandapp/e2e_jwt}"
SERIAL="${APK_E2E_SERIAL:-emulator-5554}"
BUILD_TIMEOUT="${APK_E2E_BUILD_TIMEOUT:-900}"
POLL_INTERVAL="${APK_E2E_POLL_INTERVAL:-6}"
ADB="${ADB:-/opt/homebrew/bin/adb}"

die() { echo "build_check: $*" >&2; exit 2; }

[ "$#" -ge 1 ] || die "usage: build_check.sh <repo> [provider] [ref] [moduleDir] [--no-install] [--out=DIR]"

REPO=""; PROVIDER="gitlab"; REF=""; MODULE_DIR=""
NO_INSTALL=0; OUT_DIR=""
_positional=0
for arg in "$@"; do
  case "$arg" in
    --no-install) NO_INSTALL=1 ;;
    --out=*)      OUT_DIR="${arg#--out=}" ;;
    *)
      case "$_positional" in
        0) REPO="$arg" ;;
        1) PROVIDER="$arg" ;;
        2) REF="$arg" ;;
        3) MODULE_DIR="$arg" ;;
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

if [ -z "$OUT_DIR" ]; then
  OUT_DIR="$(mktemp -d -t apk-build.XXXXXX)"
fi
mkdir -p "$OUT_DIR"
echo "build_check: out dir = $OUT_DIR"

# Locate aapt (best-effort; build still proves out without it).
find_aapt() {
  local sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
  local cand
  cand="$(ls -1 "$sdk"/build-tools/*/aapt 2>/dev/null | sort -V | tail -1 || true)"
  [ -n "$cand" ] && { echo "$cand"; return 0; }
  command -v aapt 2>/dev/null || true
}
AAPT="$(find_aapt)"

auth=(-H "Authorization: Bearer ${JWT}")

# ---- 1. POST /build ----------------------------------------------------------
body="{\"repo\":\"${REPO}\",\"gitProvider\":\"${PROVIDER}\""
[ -n "$REF" ]        && body="${body},\"ref\":\"${REF}\""
[ -n "$MODULE_DIR" ] && body="${body},\"moduleDir\":\"${MODULE_DIR}\""
body="${body}}"

post_tmp="$OUT_DIR/post.json"
post_code="$(curl -sS -o "$post_tmp" -w '%{http_code}' \
  "${auth[@]}" -H 'Content-Type: application/json' \
  -X POST --data "$body" --max-time 60 "${BASE_URL}/api/v1/apk/build" || true)"

echo "POST /apk/build repo=${REPO} provider=${PROVIDER} ref=${REF:-<default>} moduleDir=${MODULE_DIR:-<root>} http=${post_code}"
cat "$post_tmp"; echo

if [ "$post_code" != "200" ] && [ "$post_code" != "201" ] && [ "$post_code" != "202" ]; then
  echo "build_check: build did not start (http=${post_code})" >&2
  exit 1
fi

BUILD_ID="$(python3 -c '
import sys, json
try:
    d = json.load(open(sys.argv[1]))
    print(d.get("buildId") or d.get("id") or "")
except Exception:
    print("")
' "$post_tmp")"
[ -n "$BUILD_ID" ] || die "no buildId in POST response"
echo "build_check: buildId=${BUILD_ID}"

# ---- 2. poll /result until terminal ----------------------------------------
result_tmp="$OUT_DIR/result.json"
status=""
elapsed=0
while [ "$elapsed" -lt "$BUILD_TIMEOUT" ]; do
  rc="$(curl -sS -o "$result_tmp" -w '%{http_code}' "${auth[@]}" \
    --max-time 60 "${BASE_URL}/api/v1/apk/build/${BUILD_ID}/result" || true)"
  if [ "$rc" = "200" ]; then
    status="$(python3 -c '
import sys, json
try:
    d = json.load(open(sys.argv[1]))
    print(d.get("status") or "")
except Exception:
    print("")
' "$result_tmp")"
    echo "  [t+${elapsed}s] status=${status:-<none>}"
    case "$status" in
      ok|error) break ;;
    esac
  else
    echo "  [t+${elapsed}s] result http=${rc}"
  fi
  sleep "$POLL_INTERVAL"
  elapsed=$((elapsed + POLL_INTERVAL))
done

echo "---- terminal result.json ----"
cat "$result_tmp"; echo
echo "------------------------------"

if [ "$status" != "ok" ]; then
  echo "build_check: build status=${status:-<timeout>} (not ok)" >&2
  python3 -c '
import sys, json
try:
    d = json.load(open(sys.argv[1]))
    print("  stage  :", d.get("stage"))
    print("  reason :", d.get("reason"))
    c = d.get("classified") or {}
    if c: print("  classified.kind :", c.get("kind"))
    lt = d.get("logTail")
    if lt: print("  logTail (last 600 chars):\n", str(lt)[-600:])
except Exception as e:
    print("  (could not parse result:", e, ")")
' "$result_tmp" >&2 || true
  exit 1
fi

# ---- 3. fetch /apk ----------------------------------------------------------
APK="$OUT_DIR/app.apk"
apk_code="$(curl -sS -o "$APK" -w '%{http_code}' "${auth[@]}" \
  --max-time 300 "${BASE_URL}/api/v1/apk/build/${BUILD_ID}/apk" || true)"
echo "GET /apk http=${apk_code} -> ${APK} ($(wc -c < "$APK" 2>/dev/null || echo 0) bytes)"
[ "$apk_code" = "200" ] || { echo "build_check: APK download failed (http=${apk_code})" >&2; exit 1; }

server_sha="$(python3 -c '
import sys, json
try: print(json.load(open(sys.argv[1])).get("sha256") or "")
except Exception: print("")
' "$result_tmp")"
local_sha="$(shasum -a 256 "$APK" | awk "{print \$1}")"
echo "sha256 local =${local_sha}"
echo "sha256 server=${server_sha:-<none>}"
if [ -n "$server_sha" ] && [ "$server_sha" != "$local_sha" ]; then
  echo "build_check: WARNING sha256 mismatch (server vs downloaded)" >&2
fi

if [ -n "$AAPT" ]; then
  echo "---- aapt dump badging ----"
  "$AAPT" dump badging "$APK" 2>/dev/null | grep -E "^package:|launchable-activity:" || true
else
  echo "build_check: aapt not found — skipping badging (apk fetched OK)"
fi

# Verify signing (apksigner if available).
APKSIGNER="$(ls -1 "${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1 || true)"
if [ -n "$APKSIGNER" ]; then
  echo "---- apksigner verify ----"
  "$APKSIGNER" verify --print-certs "$APK" 2>/dev/null | grep -iE "verified|Signer #1 certificate DN" || echo "(apksigner verify reported issues)"
fi

if [ "$NO_INSTALL" = "1" ]; then
  echo "build_check: --no-install set — done after fetch+validate. APK at $APK"
  exit 0
fi

# ---- 4. adb install -r ------------------------------------------------------
PKG="$(python3 -c '
import sys, json
try: print(json.load(open(sys.argv[1])).get("packageId") or "")
except Exception: print("")
' "$result_tmp")"
if [ -z "$PKG" ] && [ -n "$AAPT" ]; then
  PKG="$("$AAPT" dump badging "$APK" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1)"
fi
echo "build_check: packageId=${PKG:-<unknown>}"

echo "---- adb install -r ----"
"$ADB" -s "$SERIAL" install -r "$APK" 2>&1 | tee "$OUT_DIR/install.log" || true
if ! grep -qi "Success" "$OUT_DIR/install.log"; then
  echo "build_check: adb install did not report Success" >&2
  exit 1
fi

if [ -n "$PKG" ]; then
  echo "---- launch ----"
  "$ADB" -s "$SERIAL" shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 4
  PID="$("$ADB" -s "$SERIAL" shell pidof "$PKG" 2>/dev/null | tr -d "\r" || true)"
  echo "build_check: pidof ${PKG} = ${PID:-<none>}"
  echo "---- logcat -b crash (package) ----"
  "$ADB" -s "$SERIAL" logcat -b crash -d 2>/dev/null | grep -i "$PKG" | tee "$OUT_DIR/crash.log" || true
  if [ -s "$OUT_DIR/crash.log" ]; then
    echo "build_check: CRASH captured for ${PKG} (see crash.log)" >&2
    exit 1
  fi
  if [ -z "$PID" ]; then
    echo "build_check: app not running after launch (no pid) — possible silent crash" >&2
    exit 1
  fi
  echo "build_check: RUNNING_OK NO_CRASH pkg=${PKG} pid=${PID}"
else
  echo "build_check: installed OK but packageId unknown — skipped launch check"
fi

echo "build_check: DONE ok repo=${REPO} apk=${APK}"
exit 0
