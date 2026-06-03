#!/usr/bin/env bash
# sync_unified_loop.sh — propagate the unified single-source _loop_inner.sh to
# ALL install locations (ralph + homer + autopilot) so they stay byte-identical.
#
# WHY: the unified loop is ONE prefix-agnostic file, but it lives in 3 separate
# git repos + 1 vendored WSL copy. Editing one does NOT auto-update the others.
# Run this AFTER editing the canonical copy to push it everywhere + verify sha.
#
# Canonical source of truth (edit THIS one, then run this script):
#   ~/.cursor/skills/ralph/scripts/_loop_inner.sh
#
# Targets:
#   1. ~/.cursor/skills/ralph/scripts/_loop_inner.sh         (canonical — self)
#   2. <this-project>/.cursor/skills/ralph/scripts/_loop_inner.sh   (if present)
#   3. ~/.cursor/skills/homer/scripts/_loop_inner.sh
#   4. WSL: /home/claude/openhands-ralph/bin/_loop_inner.sh  (via SSH, optional)
#
# Usage:
#   sync_unified_loop.sh                 # sync the 3 Mac copies (+ WSL if --wsl)
#   sync_unified_loop.sh --wsl           # also push to WSL (needs sshpass + creds)
#   sync_unified_loop.sh --from PATH     # use PATH as the canonical source
#   sync_unified_loop.sh --check         # verify-only: report shas, change nothing
#
# Exit non-zero if any target ends up NOT byte-identical to the canonical source.
set -uo pipefail

CANONICAL="$HOME/.cursor/skills/ralph/scripts/_loop_inner.sh"
DO_WSL=0
CHECK_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --wsl)   DO_WSL=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    --from)  CANONICAL="$2"; shift 2 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

[[ -f "$CANONICAL" ]] || { echo "FATAL: canonical source not found: $CANONICAL" >&2; exit 1; }

# Syntax-gate: never propagate a broken loop.
if ! bash -n "$CANONICAL" 2>/tmp/_sync_bashn.err; then
  echo "FATAL: canonical source fails 'bash -n' — refusing to propagate:" >&2
  cat /tmp/_sync_bashn.err >&2
  exit 1
fi

SRC_SHA="$(shasum -a 256 "$CANONICAL" | awk '{print $1}')"
echo "canonical: $CANONICAL"
echo "  sha256:  $SRC_SHA   ($(wc -l < "$CANONICAL") lines)  [bash -n OK]"
echo ""

# ---- collect Mac targets ----
declare -a MAC_TARGETS=("$HOME/.cursor/skills/homer/scripts/_loop_inner.sh")

# project-local ralph copies: search common project roots for a matching path.
# We detect them relative to where the script is invoked AND a couple known roots.
for root in "$PWD" "$HOME/src/Projects"/*/ ; do
  cand="$root/.cursor/skills/ralph/scripts/_loop_inner.sh"
  cand="${cand//\/\///}"
  [[ -f "$cand" && "$cand" != "$CANONICAL" ]] && MAC_TARGETS+=("$cand")
done
# de-dup
IFS=$'\n' read -r -d '' -a MAC_TARGETS < <(printf '%s\n' "${MAC_TARGETS[@]}" | awk '!seen[$0]++' && printf '\0')

FAIL=0

sync_one() {
  local tgt="$1"
  [[ -f "$tgt" ]] || { echo "  SKIP (missing): $tgt"; return 0; }
  local before; before="$(shasum -a 256 "$tgt" | awk '{print $1}')"
  if [[ "$before" == "$SRC_SHA" ]]; then
    echo "  ✓ already identical: $tgt"; return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    echo "  ✗ DIFFERS (check-only, not synced): $tgt"; FAIL=1; return 0
  fi
  cp "$tgt" "${tgt}.bak-sync-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  cp "$CANONICAL" "$tgt" && chmod +x "$tgt"
  local after; after="$(shasum -a 256 "$tgt" | awk '{print $1}')"
  if [[ "$after" == "$SRC_SHA" ]]; then echo "  ✓ synced: $tgt"; else echo "  ✗ SYNC FAILED: $tgt"; FAIL=1; fi
}

echo "=== Mac targets ==="
for t in "${MAC_TARGETS[@]}"; do sync_one "$t"; done

# ---- WSL target (optional) ----
if [[ "$DO_WSL" -eq 1 ]]; then
  echo ""
  echo "=== WSL target (/home/claude/openhands-ralph/bin/_loop_inner.sh) ==="
  PW_FILE="$HOME/.config/openhandapp/wsl_password"
  if [[ ! -r "$PW_FILE" ]]; then
    echo "  ✗ WSL password file not readable ($PW_FILE) — skipping WSL"; FAIL=1
  elif ! command -v sshpass >/dev/null 2>&1; then
    echo "  ✗ sshpass not installed — skipping WSL"; FAIL=1
  else
    PW="$(cat "$PW_FILE")"
    HOST="MVRAdmin@100.74.102.102"
    wsl_run() {
      local b64; b64=$(printf '%s' "$1" | base64); local a=0 out=""
      while [ "$a" -lt 5 ]; do a=$((a+1))
        out=$(sshpass -p "$PW" ssh -o StrictHostKeyChecking=no "$HOST" \
          "wsl -d Ubuntu-24.04 --user claude -- bash -lc \"echo $b64 | base64 -d | bash\"" 2>&1 \
          | grep -vE "WARNING|vulnerable|upgraded|post-quantum")
        echo "$out" | grep -q "Permission denied" || { echo "$out"; return 0; }
        sleep 2
      done
      echo "$out"; return 1
    }
    if [[ "$CHECK_ONLY" -eq 1 ]]; then
      remote_sha=$(wsl_run 'sha256sum /home/claude/openhands-ralph/bin/_loop_inner.sh 2>/dev/null | cut -d" " -f1')
      remote_sha="$(printf '%s' "$remote_sha" | tr -d ' \n\r')"
      if [[ "$remote_sha" == "$SRC_SHA" ]]; then echo "  ✓ WSL already identical"; else echo "  ✗ WSL DIFFERS ($remote_sha)"; FAIL=1; fi
    else
      # chunked base64 transfer (robust against intermittent ssh auth)
      base64 -i "$CANONICAL" > /tmp/_sync_uni.b64
      rm -f /tmp/_sync_chunk_*; split -b 6000 /tmp/_sync_uni.b64 /tmp/_sync_chunk_
      wsl_run 'cp /home/claude/openhands-ralph/bin/_loop_inner.sh /home/claude/openhands-ralph/bin/_loop_inner.sh.bak-sync-$(date +%Y%m%d-%H%M%S) 2>/dev/null; rm -f /tmp/_sync_part_*' >/dev/null
      i=0
      for c in /tmp/_sync_chunk_*; do
        part=$(printf "%03d" "$i"); content=$(cat "$c"); exp=$(wc -c < "$c" | tr -d ' ')
        attempt=0
        while [ "$attempt" -lt 5 ]; do attempt=$((attempt+1))
          got=$(sshpass -p "$PW" ssh -o StrictHostKeyChecking=no "$HOST" \
            "wsl -d Ubuntu-24.04 --user claude -- bash -lc \"printf %s '$content' > /tmp/_sync_part_$part; wc -c < /tmp/_sync_part_$part\"" 2>/dev/null \
            | grep -vE "WARNING|vulnerable|upgraded|post-quantum" | tr -d ' \n\r')
          # last chunk may be 1 byte short (trailing newline stripped by $()) — accept exp or exp-1
          [ "$got" = "$exp" ] || [ "$got" = "$((exp-1))" ] && break
          sleep 1
        done
        i=$((i+1))
      done
      remote_sha=$(wsl_run 'cat /tmp/_sync_part_* > /tmp/_sync_uni.full; base64 -d /tmp/_sync_uni.full > /tmp/_sync_loop.sh 2>/dev/null; sha256sum /tmp/_sync_loop.sh | cut -d" " -f1')
      remote_sha="$(printf '%s' "$remote_sha" | tr -d ' \n\r')"
      if [[ "$remote_sha" == "$SRC_SHA" ]]; then
        wsl_run 'set -e; bash -n /tmp/_sync_loop.sh && cp /tmp/_sync_loop.sh /home/claude/openhands-ralph/bin/_loop_inner.sh && chmod +x /home/claude/openhands-ralph/bin/_loop_inner.sh; rm -f /tmp/_sync_part_* /tmp/_sync_uni.full /tmp/_sync_loop.sh; echo WSL_DEPLOYED' >/dev/null
        echo "  ✓ WSL synced + verified (sha256 match)"
      else
        echo "  ✗ WSL transfer checksum mismatch ($remote_sha) — NOT installed"; FAIL=1
      fi
      rm -f /tmp/_sync_uni.b64 /tmp/_sync_chunk_*
    fi
  fi
else
  echo ""
  echo "(WSL not synced — pass --wsl to also push to /home/claude/openhands-ralph/bin/)"
fi

echo ""
if [[ "$FAIL" -eq 0 ]]; then
  echo "ALL TARGETS IN SYNC ✓  (sha256 $SRC_SHA)"
else
  echo "SOME TARGETS OUT OF SYNC ✗  — review output above."
fi
exit "$FAIL"
