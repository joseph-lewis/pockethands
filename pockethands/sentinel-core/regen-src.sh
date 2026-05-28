#!/usr/bin/env bash
# Regenerate sentinel-core-src.tgz from /Users/bigsms/src/Personal/Sentinal/.
#
# Run this on the Mac whenever Sentinel master moves. The output tarball
# becomes the Docker build context for the shared core (Dockerfile in this
# dir COPYs it in, then extracts inside the container so better-sqlite3
# rebuilds against the Linux ABI).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SENTINEL_SRC="${SENTINEL_SRC:-/Users/bigsms/src/Personal/Sentinal}"
STAGING="$(mktemp -d -t sentinel-core-staging.XXXXXX)"
OUT="$HERE/sentinel-core-src.tgz"

if [ ! -d "$SENTINEL_SRC" ]; then
  echo "ERROR: SENTINEL_SRC not found: $SENTINEL_SRC" >&2
  echo "Set SENTINEL_SRC env var if your Sentinel checkout lives elsewhere." >&2
  exit 1
fi

echo "==> Staging Sentinel monorepo source from $SENTINEL_SRC ..."
echo "    (mirrors .dockerignore; excludes node_modules, dist, gui, docs, .git, etc.)"
rsync -a \
  --exclude='node_modules' \
  --exclude='dist' \
  --exclude='.turbo' \
  --exclude='.next' \
  --exclude='.cache' \
  --exclude='.vite' \
  --exclude='.env' \
  --exclude='.env.local' \
  --exclude='data' \
  --exclude='*.db' \
  --exclude='*.db-shm' \
  --exclude='*.db-wal' \
  --exclude='.git' \
  --exclude='.github' \
  --exclude='.vscode' \
  --exclude='.idea' \
  --exclude='coverage' \
  --exclude='*.log' \
  --exclude='.DS_Store' \
  --exclude='docs' \
  --exclude='PRD.md' \
  --exclude='README.md' \
  --exclude='.cursor' \
  --exclude='.ralph' \
  --exclude='apps/gui' \
  "$SENTINEL_SRC/" "$STAGING/"

echo "==> Tarball ..."
( cd "$STAGING" && tar czf "$OUT" . )

echo "==> Cleanup ..."
rm -rf "$STAGING"

SIZE_BYTES="$(stat -f "%z" "$OUT" 2>/dev/null || stat -c "%s" "$OUT")"
echo
echo "    output:  $OUT"
echo "    size:    $(printf '%.1f' "$(echo "$SIZE_BYTES/1024" | bc -l)") KB"
echo "    files:   $(tar tzf "$OUT" | wc -l | tr -d ' ')"
echo
echo "Done. Next: rsync this dir to WSL and rebuild the sentinel-core compose."
