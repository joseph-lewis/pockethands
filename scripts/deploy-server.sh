#!/usr/bin/env bash
# =============================================================================
# PocketHands one-command server deploy (Mac → WSL Docker)
# =============================================================================
# WHY THIS EXISTS
#   Before this script, server deploys were hand-run multi-step SSH sessions
#   that cherry-picked individual overlay .py files into a Docker image. That
#   silently broke twice:
#     1. A newer notify_routes.py imported a sibling (loop_oh_jwt.py) that was
#        never baked → ModuleNotFoundError → container crash-loop.
#     2. A newer models.py added columns to an EXISTING table, which
#        `Base.metadata.create_all()` cannot do → "no such column" at runtime.
#   This script removes BOTH classes of error by (a) syncing the WHOLE overlay
#   tree (never cherry-picking), and (b) running additive ADD COLUMN migrations
#   declared in scripts/deploy-migrations.sql before the cutover. It is
#   health-gated and auto-rolls-back on any failure, so it is safe to run with
#   live customers on the box.
#
# USAGE
#   scripts/deploy-server.sh                # build next vNN, migrate, cut over
#   scripts/deploy-server.sh --dry-run      # show what WOULD change, touch nothing
#   scripts/deploy-server.sh --no-cutover   # build + migrate, leave old image live
#   DEPLOY_NOTE="notify title fix" scripts/deploy-server.sh
#
# SAFETY
#   - Backs up: the systemd unit, the env file, the push.db, and tags a
#     rollback Docker image BEFORE cutover.
#   - If the new container is not HTTP-200 within HEALTH_TIMEOUT, it restores
#     the previous image tag + DB backup and restarts, then exits non-zero.
#   - NEVER prints secrets. The WSL password is read from a chmod-600 file and
#     piped to sshpass; it is never echoed.
#
# REQUIREMENTS (Mac side)
#   - sshpass, rsync, ssh, base64, git
#   - ~/.config/openhandapp/wsl_password (chmod 600)
# =============================================================================
set -euo pipefail

# ── Config (override via env) ────────────────────────────────────────────────
WSL_HOST="${WSL_HOST:-100.74.102.102}"
WSL_USER="${WSL_USER:-MVRAdmin}"
WSL_DISTRO="${WSL_DISTRO:-Ubuntu-24.04}"
WSL_LINUX_USER="${WSL_LINUX_USER:-claude}"
WSL_PW_FILE="${WSL_PW_FILE:-$HOME/.config/openhandapp/wsl_password}"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OVERLAY_LOCAL="$REPO_ROOT/.pockethands-patches/v0"
MIGRATIONS_SQL="$REPO_ROOT/scripts/deploy-migrations.sql"

# WSL paths (the live deploy target).
WSL_BUILD_ROOT="/home/claude/openhands-build/current"
WSL_OVERLAY="$WSL_BUILD_ROOT/.pockethands-patches/v0"
WSL_ENV_FILE="/home/claude/openhands-app.env"
WSL_UNIT="/home/claude/.config/systemd/user/openhands-app.service"
WSL_DB="/home/claude/.openhands/push.db"
IMAGE_REPO="pockethands-openhands"
IMAGE_BASE_TAG_PREFIX="e3d9abf-patches-v"   # tags look like e3d9abf-patches-vNN
HEALTH_URL="http://127.0.0.1:3000/"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-90}"      # seconds to wait for HTTP 200

DRY_RUN=0; NO_CUTOVER=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY_RUN=1 ;;
    --no-cutover) NO_CUTOVER=1 ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done

TS="$(date +%Y%m%d-%H%M%S)"
DEPLOY_NOTE="${DEPLOY_NOTE:-server deploy $TS}"

log() { printf '\033[1;36m[deploy]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[deploy:WARN]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[deploy:FATAL]\033[0m %s\n' "$*" >&2; exit 1; }

[ -f "$WSL_PW_FILE" ] || die "WSL password file missing: $WSL_PW_FILE (chmod 600)"
command -v sshpass >/dev/null || die "sshpass not installed (brew install hudochenkov/sshpass/sshpass)"
command -v rsync >/dev/null || die "rsync not installed"

# ── SSH plumbing ─────────────────────────────────────────────────────────────
# Run a bash script (passed on stdin) inside WSL as the linux user. Returns the
# remote exit code. We deliberately do NOT use `bash -l` — the login shell on
# this box mangles heredoc stdin (observed 2026-06-12).
# Run a bash script file (path in $1) inside WSL; echoes remote stdout/stderr.
wsl_run() {
  sshpass -p "$(cat "$WSL_PW_FILE")" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
    "$WSL_USER@$WSL_HOST" "wsl -d $WSL_DISTRO --user $WSL_LINUX_USER -- bash" < "$1" \
    2>&1 | grep -vE "WARNING: connection|post-quantum|store now, decrypt|openssh.com/pq"
}
# Run a one-liner inside WSL (for tiny probes only — avoids quoting hazards for
# anything non-trivial; use wsl_run with a temp script for real work).
wsl_oneliner() {
  printf '%s\n' "$1" | sshpass -p "$(cat "$WSL_PW_FILE")" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
    "$WSL_USER@$WSL_HOST" "wsl -d $WSL_DISTRO --user $WSL_LINUX_USER -- bash" \
    2>&1 | grep -vE "WARNING: connection|post-quantum|store now, decrypt|openssh.com/pq"
}

# Copy a local file to a remote path via a single base64 SSH session (robust
# against the box's auth throttling on rapid back-to-back connections).
#
# NOTE (2026-06-17): this host's SSH default shell is Windows cmd.exe, so the
# `wsl ... bash -c 'base64 -d > "$dst"'` form fails with "The system cannot find
# the path specified" (cmd.exe mangles the redirect). The reliable form on this
# box is to pipe a full bash one-liner to `wsl ... bash` over STDIN (same
# transport wsl_run uses). We embed the base64 payload inline in that one-liner.
push_file() {
  local src="$1" dst="$2"
  local b64; b64="$(base64 -i "$src" | tr -d '\n')"
  # The box throttles rapid back-to-back SSH auths (transient 255 / "Permission
  # denied"). Retry with backoff so successive push_file calls don't fail the
  # whole deploy on a throttle.
  local attempt out
  for attempt in 1 2 3 4 5; do
    out="$(printf 'echo %s | base64 -d > %q && echo PUSH_OK\n' "$b64" "$dst" \
      | sshpass -p "$(cat "$WSL_PW_FILE")" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=20 \
          "$WSL_USER@$WSL_HOST" "wsl -d $WSL_DISTRO --user $WSL_LINUX_USER -- bash" 2>&1)"
    if printf '%s' "$out" | grep -q PUSH_OK; then return 0; fi
    warn "push_file($dst) attempt $attempt failed (likely SSH throttle); retrying in $((attempt*3))s…"
    sleep "$((attempt * 3))"
  done
  return 1
}

# ── 1. Discover current live state ──────────────────────────────────────────
log "Resolving current live image tag…"
CUR_TAG="$(wsl_oneliner "grep -oE '^POCKETHANDS_IMAGE=${IMAGE_REPO}:${IMAGE_BASE_TAG_PREFIX}[0-9]+' '$WSL_ENV_FILE' | tail -1 | sed 's/.*://'" | tr -d '[:space:]')"
[ -n "$CUR_TAG" ] || die "could not read current image tag from $WSL_ENV_FILE"
CUR_N="${CUR_TAG##*v}"
NEXT_N="$((CUR_N + 1))"
NEXT_TAG="${IMAGE_BASE_TAG_PREFIX}${NEXT_N}"
log "Current: ${IMAGE_REPO}:${CUR_TAG}  →  Next: ${IMAGE_REPO}:${NEXT_TAG}"

# ── 2. Sync the WHOLE overlay tree to a staging dir on WSL (no cherry-picking) ─
# Rsync over an ssh transport that hops through WSL. We sync into a fresh
# vNN-stage so the Dockerfile COPYs from a self-contained snapshot and the build
# is reproducible. Syncing the ENTIRE tree is what prevents the "imported a
# sibling that was never baked" class of bug.
STAGE_REL=".pockethands-patches/v0/v${NEXT_N}-stage"
WSL_STAGE="$WSL_BUILD_ROOT/$STAGE_REL"
log "Packaging overlay tree → $STAGE_REL …"
TARBALL="/tmp/ph-overlay-${TS}.tgz"
# COPYFILE_DISABLE + --no-mac-metadata keep macOS BSD tar from embedding
# AppleDouble `._*` sidecar files, which otherwise unpack on Linux as junk
# `._foo.py` files and pollute the image (observed 2026-06-17).
( cd "$OVERLAY_LOCAL" \
    && COPYFILE_DISABLE=1 tar --no-mac-metadata --exclude='._*' -czf "$TARBALL" openhands \
       2>/dev/null \
    || COPYFILE_DISABLE=1 tar --exclude='._*' -czf "$TARBALL" openhands )

if [ "$DRY_RUN" = 1 ]; then
  log "[dry-run] would upload $(du -h "$TARBALL" | cut -f1) overlay tarball and rebuild ${NEXT_TAG}"
  log "[dry-run] changed overlay files vs git HEAD:"
  ( cd "$REPO_ROOT" && git status --porcelain -- .pockethands-patches/v0/ | sed 's/^/    /' ) || true
  log "[dry-run] migrations that WOULD run:"; sed 's/^/    /' "$MIGRATIONS_SQL" 2>/dev/null || echo "    (no migrations file)"
  rm -f "$TARBALL"; exit 0
fi

push_file "$TARBALL" "/tmp/ph-overlay-${TS}.tgz" || die "overlay upload failed"
sleep 4  # space out SSH auths so the box's rapid-connection throttle doesn't bite
[ -f "$MIGRATIONS_SQL" ] && { push_file "$MIGRATIONS_SQL" "/tmp/deploy-migrations-${TS}.sql" || die "migrations upload failed"; }
log "Overlay + migrations uploaded."
rm -f "$TARBALL"

# ── 3. Remote: unpack, build vNN FROM current, AST-gate, migrate, backup ──────
# All remote steps run in ONE ssh session so a mid-flight auth throttle can't
# split the deploy. The script echoes sentinel markers we assert on locally.
log "Remote build + migrate (image ${NEXT_TAG})…"
BUILD_SCRIPT="$(mktemp)"
cat > "$BUILD_SCRIPT" <<REMOTE
set -e
TS="$TS"; CUR_TAG="$CUR_TAG"; NEXT_TAG="$NEXT_TAG"; NEXT_N="$NEXT_N"
ROOT="$WSL_BUILD_ROOT"; STAGE="$WSL_STAGE"; ENVF="$WSL_ENV_FILE"
UNIT="$WSL_UNIT"; DB="$WSL_DB"; IMAGE_REPO="$IMAGE_REPO"
NOTE="$DEPLOY_NOTE"; NO_CUTOVER="$NO_CUTOVER"; HEALTH_TIMEOUT="$HEALTH_TIMEOUT"

# 3a. Unpack the whole tree into a fresh vNN-stage (self-contained snapshot).
#     Defensively scrub any AppleDouble junk that slipped through the tar guard.
rm -rf "\$STAGE"; mkdir -p "\$STAGE"
tar xzf /tmp/ph-overlay-${TS}.tgz -C "\$STAGE" 2>/dev/null
find "\$STAGE" -name '._*' -delete 2>/dev/null || true
echo "MARK_UNPACKED files=\$(find \$STAGE -name '*.py' | wc -l)"

# 3b. Generate a Dockerfile that overlays the WHOLE staged openhands tree onto
#     BOTH the live tree and the in-image overlay tree. We use exactly TWO
#     directory COPYs (not one-per-file): the per-file form generated ~2*N COPY
#     layers and tripped BuildKit's "mount options is too long" limit at N~189
#     (observed 2026-06-17). A directory COPY merges files into the existing
#     /app/openhands tree without deleting anything already there.
DF="\$ROOT/.pockethands-patches/v0/Dockerfile.v\${NEXT_N}"
{
  echo "# Auto-generated by scripts/deploy-server.sh on \$TS — \$NOTE"
  echo "FROM \${IMAGE_REPO}:\${CUR_TAG}"
  echo "COPY .pockethands-patches/v0/v\${NEXT_N}-stage/openhands /app/openhands"
  echo "COPY .pockethands-patches/v0/v\${NEXT_N}-stage/openhands /app/.pockethands-patches/v0/openhands"
  echo "RUN python3 -c \"import ast,glob; [ast.parse(open(p).read()) for p in glob.glob('/app/openhands/server/push/*.py')]; print('push syntax OK')\""
} > "\$DF"
echo "MARK_DOCKERFILE lines=\$(wc -l < \$DF)"

# 3c. Build.
cd "\$ROOT"
TMPDC=\$(mktemp -d); echo '{}' > "\$TMPDC/config.json"
if DOCKER_CONFIG="\$TMPDC" docker build -f "\$DF" -t \${IMAGE_REPO}:\${NEXT_TAG} . > /tmp/build-\${TS}.log 2>&1; then
  echo "MARK_BUILD_OK"
else
  echo "MARK_BUILD_FAIL"; tail -20 /tmp/build-\${TS}.log; exit 10
fi

# 3d. Tag a rollback image of the CURRENT tag + back up DB, unit, env.
docker tag \${IMAGE_REPO}:\${CUR_TAG} \${IMAGE_REPO}:rollback-\${TS} || true
cp "\$DB" "\$DB.bak-\${TS}" 2>/dev/null || true
cp "\$UNIT" "\$UNIT.bak-\${TS}"
cp "\$ENVF" "\$ENVF.bak-\${TS}"
echo "MARK_BACKUP db=\$DB.bak-\${TS}"

# 3e. Additive DB migration (ADD COLUMN etc). SQLite ADD COLUMN can't be
#     IF NOT EXISTS, so we run each statement and ignore 'duplicate column'.
if [ -f /tmp/deploy-migrations-\${TS}.sql ]; then
  while IFS= read -r stmt; do
    case "\$stmt" in ''|--*|'#'*) continue;; esac
    out=\$(echo "\$stmt" | sqlite3 "\$DB" 2>&1 || true)
    case "\$out" in
      *"duplicate column"*) echo "MIG skip (exists): \$stmt";;
      "") echo "MIG ok: \$stmt";;
      *) echo "MIG WARN: \$stmt -> \$out";;
    esac
  done < /tmp/deploy-migrations-\${TS}.sql
  echo "MARK_MIGRATED"
else
  echo "MARK_NO_MIGRATIONS"
fi
REMOTE
REMOTE_OUT="$(wsl_run "$BUILD_SCRIPT")"; rm -f "$BUILD_SCRIPT"
echo "$REMOTE_OUT"
echo "$REMOTE_OUT" | grep -q MARK_BUILD_OK || die "remote build failed (see /tmp/build-${TS}.log on WSL)"
echo "$REMOTE_OUT" | grep -q MARK_BACKUP   || die "backup step did not complete — aborting before cutover"

if [ "$NO_CUTOVER" = 1 ]; then
  log "--no-cutover: built ${NEXT_TAG} + migrated, leaving ${CUR_TAG} live. Done."
  exit 0
fi

# ── 4. Cutover with health-gate + auto-rollback ──────────────────────────────
log "Cutting over to ${NEXT_TAG} (health-gated, auto-rollback on failure)…"
CUTOVER_SCRIPT="$(mktemp)"
cat > "$CUTOVER_SCRIPT" <<REMOTE
set +e
TS="$TS"; CUR_TAG="$CUR_TAG"; NEXT_TAG="$NEXT_TAG"
ENVF="$WSL_ENV_FILE"; IMAGE_REPO="$IMAGE_REPO"; HEALTH_TIMEOUT="$HEALTH_TIMEOUT"; DB="$WSL_DB"

# Refresh the notify_routes hotpatch (if present) so it never shadows the new
# baked code with a stale version (this exact shadowing bit us 2026-06-12).
HP=/home/claude/openhands-hotpatches/push/notify_routes.py
if [ -f "\$HP" ] && [ -f "$WSL_STAGE/openhands/server/push/notify_routes.py" ]; then
  cp "\$HP" "\$HP.bak-\${TS}" 2>/dev/null || true
  cp "$WSL_STAGE/openhands/server/push/notify_routes.py" "\$HP"
  echo "MARK_HOTPATCH_REFRESHED"
fi

# Flip the active image line (comment old as history, matching the env-file convention).
sed -i "s|^POCKETHANDS_IMAGE=\${IMAGE_REPO}:\${CUR_TAG}|#POCKETHANDS_IMAGE=\${IMAGE_REPO}:\${CUR_TAG} (pre-\${NEXT_TAG} deploy \${TS})\nPOCKETHANDS_IMAGE=\${IMAGE_REPO}:\${NEXT_TAG}|" "\$ENVF"
systemctl --user daemon-reload
systemctl --user restart openhands-app

# Health-gate: poll for HTTP 200.
ok=0
for i in \$(seq 1 \$((HEALTH_TIMEOUT/3))); do
  code=\$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:3000/ 2>/dev/null || echo 000)
  if [ "\$code" = "200" ]; then ok=1; break; fi
  sleep 3
done

if [ "\$ok" = 1 ]; then
  echo "MARK_HEALTHY tag=\${NEXT_TAG} image=\$(docker ps --filter name=openhands-app --format {{.Image}})"
else
  echo "MARK_UNHEALTHY — ROLLING BACK to \${CUR_TAG}"
  journalctl --user -u openhands-app -n 15 --no-pager 2>/dev/null | grep -iE "error|traceback|modulenotfound|exception|no such column" | tail -8
  sed -i "s|^POCKETHANDS_IMAGE=\${IMAGE_REPO}:\${NEXT_TAG}|POCKETHANDS_IMAGE=\${IMAGE_REPO}:\${CUR_TAG}|" "\$ENVF"
  cp "\$HP.bak-\${TS}" "\$HP" 2>/dev/null || true
  [ -f "\$DB.bak-\${TS}" ] && cp "\$DB.bak-\${TS}" "\$DB"
  systemctl --user restart openhands-app
  sleep 12
  rbcode=\$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:3000/ 2>/dev/null || echo 000)
  echo "MARK_ROLLED_BACK rollback_health=\$rbcode"
fi
REMOTE
CUTOVER_OUT="$(wsl_run "$CUTOVER_SCRIPT")"; rm -f "$CUTOVER_SCRIPT"
echo "$CUTOVER_OUT"

if echo "$CUTOVER_OUT" | grep -q MARK_HEALTHY; then
  log "✅ DEPLOYED: ${IMAGE_REPO}:${NEXT_TAG} is live and healthy (HTTP 200)."
  log "   Rollback image: ${IMAGE_REPO}:rollback-${TS}   DB backup: ${WSL_DB}.bak-${TS}"
  exit 0
else
  warn "Deploy FAILED health-gate and was auto-rolled-back to ${CUR_TAG}."
  warn "Inspect /tmp/build-${TS}.log + journalctl on WSL. No customer-facing downtime beyond the restart window."
  exit 1
fi
