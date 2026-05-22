#!/usr/bin/env bash
# T-AP2-S5 — Migrate joseph-lewis's server-side Sentinel projects into the
# `joseph-lewis/<original-name>` namespace prefix (PRD §4.3.5, §7; tracker
# line "T-AP2-S5 [VERIFY]").
#
# Idempotent forward migration + rollback. Operates on a SQLite Sentinel DB
# through the `sqlite3` CLI. Renames every row of the `projects` table whose
# `name` is not already under the `joseph-lewis/` prefix. The project `id`
# (Sentinel's stable random key) and the `runs` table are NEVER touched, so
# foreign keys keyed on `project_id` survive the rename untouched.
#
# Usage:
#   T-AP2-S5-2026-05-22-migrate.sh [DB_PATH]              # forward migration
#   T-AP2-S5-2026-05-22-migrate.sh --rollback [DB_PATH]   # restore newest .bak
#
# DB_PATH defaults to $SENTINEL_DB_PATH, then /data/sentinel.db (the value
# the live `oh-mcp-sentinel` container exports).
#
# Exit codes (guardrail "Infra scripts must exit 1 on any DONE-criterion
# failure"):
#   0  success — including the vacuous no-op when the DB does not exist, has
#      no `projects` table, or every project is already prefixed.
#   1  any DONE-criterion failure (missing sqlite3, backup failed, project
#      count changed, a project left unprefixed, rollback backup missing).
set -u

PREFIX="joseph-lewis/"
TABLE="projects"
COL="name"
TS_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

MODE="forward"
if [ "${1:-}" = "--rollback" ]; then
  MODE="rollback"
  shift
fi
DB_PATH="${1:-${SENTINEL_DB_PATH:-/data/sentinel.db}}"

FAIL=0

sql() { sqlite3 "${DB_PATH}" "$1"; }

has_projects_table() {
  local n
  n="$(sqlite3 "${DB_PATH}" \
        "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='${TABLE}';" \
        2>/dev/null || echo 0)"
  [ "${n}" = "1" ]
}

echo "=== T-AP2-S5 sentinel-project migration (${MODE}) @ ${TS_UTC} ==="
echo "DB_PATH=${DB_PATH}"

# ----------------------------- rollback -----------------------------
# Rollback only restores a .bak snapshot — needs `cp`/`ls`, not sqlite3.
if [ "${MODE}" = "rollback" ]; then
  BAK="$(ls -1t "${DB_PATH}".bak.t-ap2-s5.* 2>/dev/null | head -n1 || true)"
  if [ -z "${BAK}" ] || [ ! -f "${BAK}" ]; then
    echo "FAIL: no rollback backup found matching ${DB_PATH}.bak.t-ap2-s5.*"
    exit 1
  fi
  echo "Restoring ${DB_PATH} from ${BAK}"
  if ! cp "${BAK}" "${DB_PATH}"; then
    echo "FAIL: restore copy failed"
    exit 1
  fi
  echo "OK: rolled back to ${BAK}"
  echo "=== T-AP2-S5 rollback end FAIL=0 ==="
  exit 0
fi

# ----------------------------- forward ------------------------------
# DB-absent is a vacuous no-op and needs no sqlite3 at all — check it first
# so the script runs cleanly on a host/container where the DB was never
# created (the live `oh-mcp-sentinel` container state, 2026-05-22).
if [ ! -f "${DB_PATH}" ]; then
  echo "INFO: Sentinel DB does not exist at ${DB_PATH}."
  echo "INFO: nothing to migrate — 0 projects renamed (vacuous no-op)."
  echo "=== T-AP2-S5 migration end FAIL=0 (PRE=0 POST=0 PREFIXED=0) ==="
  exit 0
fi

# Everything below mutates/queries the DB and therefore requires sqlite3.
if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "FAIL: sqlite3 CLI not found on PATH (required to migrate a populated DB)"
  exit 1
fi

if ! has_projects_table; then
  echo "INFO: DB exists but has no '${TABLE}' table — Sentinel not yet initialised."
  echo "INFO: nothing to migrate — 0 projects renamed (vacuous no-op)."
  echo "=== T-AP2-S5 migration end FAIL=0 (PRE=0 POST=0 PREFIXED=0) ==="
  exit 0
fi

PRE_TOTAL="$(sql "SELECT count(*) FROM ${TABLE};")"
PRE_PREFIXED="$(sql "SELECT count(*) FROM ${TABLE} WHERE ${COL} LIKE '${PREFIX}%';")"
PRE_UNPREFIXED="$(sql "SELECT count(*) FROM ${TABLE} WHERE ${COL} NOT LIKE '${PREFIX}%';")"
echo "PRE_TOTAL=${PRE_TOTAL} PRE_PREFIXED=${PRE_PREFIXED} PRE_UNPREFIXED=${PRE_UNPREFIXED}"

# Idempotent fast-path: nothing to do (0 projects, or all already prefixed).
# No backup taken so a later rollback always targets a genuine pre-migration
# snapshot rather than an already-migrated DB.
if [ "${PRE_UNPREFIXED}" = "0" ]; then
  echo "INFO: ${PRE_TOTAL} project(s), 0 unprefixed — already migrated (idempotent no-op)."
  echo "=== T-AP2-S5 migration end FAIL=0 (PRE=${PRE_TOTAL} POST=${PRE_TOTAL} PREFIXED=${PRE_PREFIXED}) ==="
  exit 0
fi

# Backup before mutation. Guard: never clobber an existing snapshot.
BAK="${DB_PATH}.bak.t-ap2-s5.${TS_UTC//:/}"
if [ -f "${BAK}" ]; then
  echo "INFO: backup already present at ${BAK} (idempotent re-run) — not overwritten"
else
  if cp "${DB_PATH}" "${BAK}"; then
    echo "OK: backup at ${BAK}"
  else
    echo "FAIL: backup copy failed"
    FAIL=1
  fi
fi
if [ "${FAIL}" -ne 0 ]; then
  echo "=== T-AP2-S5 abort before mutation FAIL=1 ==="
  exit 1
fi

# Idempotent rename: only rows not already under the prefix.
if ! sql "UPDATE ${TABLE} SET ${COL} = '${PREFIX}' || ${COL} WHERE ${COL} NOT LIKE '${PREFIX}%';"; then
  echo "FAIL: UPDATE failed"
  FAIL=1
fi

POST_TOTAL="$(sql "SELECT count(*) FROM ${TABLE};")"
POST_PREFIXED="$(sql "SELECT count(*) FROM ${TABLE} WHERE ${COL} LIKE '${PREFIX}%';")"
POST_UNPREFIXED="$(sql "SELECT count(*) FROM ${TABLE} WHERE ${COL} NOT LIKE '${PREFIX}%';")"
echo "POST_TOTAL=${POST_TOTAL} POST_PREFIXED=${POST_PREFIXED} POST_UNPREFIXED=${POST_UNPREFIXED}"

# Assertions — iter-12 oracle follow-up #1: post count == pre count, all prefixed.
if [ "${PRE_TOTAL}" != "${POST_TOTAL}" ]; then
  echo "FAIL: project count changed (pre=${PRE_TOTAL} post=${POST_TOTAL})"
  FAIL=1
fi
if [ "${POST_UNPREFIXED}" != "0" ]; then
  echo "FAIL: ${POST_UNPREFIXED} project(s) still unprefixed after migration"
  FAIL=1
fi
if [ "${POST_PREFIXED}" != "${POST_TOTAL}" ]; then
  echo "FAIL: not every project is under '${PREFIX}' (prefixed=${POST_PREFIXED} total=${POST_TOTAL})"
  FAIL=1
fi

if [ "${FAIL}" -eq 0 ]; then
  echo "OK: all ${POST_TOTAL} project(s) now under '${PREFIX}' namespace"
fi
echo "=== T-AP2-S5 migration end FAIL=${FAIL} ==="
exit "${FAIL}"
