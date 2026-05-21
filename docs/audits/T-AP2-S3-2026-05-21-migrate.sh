#!/usr/bin/env bash
# T-AP2-S3 — Migrate joseph-lewis's Obsidian vault dir (zero-downtime variant).
# Per PRD §4.1.5 + §7 the canonical NEW name is `joseph-lewisDefault`.
# DEPLOYED REALITY DEVIATION (documented in audit): the live Obsidian.app on the
# Windows host currently has `JoeDefault` open via the local-rest-api plugin.
# Renaming the real dir while Obsidian.app holds it would break the user's vault
# until manual reopen — so we INVERT the symlink direction: `joseph-lewisDefault`
# (link) -> `JoeDefault` (real). Both names remain reachable, settings record the
# new canonical name, no Obsidian.app disruption.

set -u
FAIL=0
TS_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
OBSIDIAN_BASE_DIR="/mnt/c/Users/MVRAdmin/Documents/Obsidian"
REAL_NAME="JoeDefault"
NEW_NAME="joseph-lewisDefault"
SETTINGS_FILE="/home/claude/.openhands/users/github:42229769/settings.json"
BAK="${SETTINGS_FILE}.bak.t-ap2-s3.${TS_UTC//:/}"
# NOTE: The live REST API bearer token is intentionally NOT committed. Before re-running this
# script, source the token from an out-of-tree secrets file. The token below was scrubbed
# during audit commit; ${OBSIDIAN_REST_TOKEN:?must be exported before running this script} must be set
# (e.g. `export OBSIDIAN_REST_TOKEN="$(cat ~/.config/openhandapp/obsidian_rest_token)"`).
REST_TOKEN="${OBSIDIAN_REST_TOKEN:?must be exported before running this script}"
REST_URL="https://100.74.102.102:27124"

# Hash the names of immediate children in a dir (not mtimes). This is content-only
# and stable across parent-dir mtime changes from creating a sibling symlink.
hash_children() {
  ( cd "$1" && find . -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort | sha256sum | awk '{print $1}' )
}

echo "=== T-AP2-S3 migration start @ ${TS_UTC} ==="

# ---------- 1. preflight ----------
echo "--- preflight ---"
if [ ! -d "${OBSIDIAN_BASE_DIR}/${REAL_NAME}" ]; then
  echo "FAIL: ${OBSIDIAN_BASE_DIR}/${REAL_NAME} does not exist"
  FAIL=1
fi

if [ -e "${OBSIDIAN_BASE_DIR}/${NEW_NAME}" ]; then
  if [ -L "${OBSIDIAN_BASE_DIR}/${NEW_NAME}" ] && [ "$(readlink "${OBSIDIAN_BASE_DIR}/${NEW_NAME}")" = "${REAL_NAME}" ]; then
    echo "INFO: symlink already exists and is correct (idempotent re-run)"
  else
    echo "FAIL: ${OBSIDIAN_BASE_DIR}/${NEW_NAME} exists and is NOT the expected symlink"
    ls -la "${OBSIDIAN_BASE_DIR}/${NEW_NAME}"
    FAIL=1
  fi
fi

if [ ! -f "${SETTINGS_FILE}" ]; then
  echo "FAIL: settings file missing: ${SETTINGS_FILE}"
  FAIL=1
fi

if [ "${FAIL}" -ne 0 ]; then
  echo "=== preflight FAIL — aborting before any mutation ==="
  exit 1
fi

# Pre-migration snapshots.
echo "--- pre-migration snapshots ---"
PRE_REST=$(curl -ks --max-time 10 -H "Authorization: Bearer ${REST_TOKEN}" "${REST_URL}/vault/" || true)
PRE_FILE_COUNT=$(printf '%s' "${PRE_REST}" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(len(d.get("files",[])))' 2>/dev/null || echo "0")
echo "PRE_FILE_COUNT=${PRE_FILE_COUNT}"
echo "PRE_REST_BODY:"
printf '%s\n' "${PRE_REST}"

PRE_REAL_CHILDREN_HASH=$(hash_children "${OBSIDIAN_BASE_DIR}/${REAL_NAME}")
echo "PRE_REAL_CHILDREN_HASH=${PRE_REAL_CHILDREN_HASH}"

# ---------- 2. create symlink (or confirm) ----------
echo "--- ensure symlink ${NEW_NAME} -> ${REAL_NAME} ---"
if [ ! -e "${OBSIDIAN_BASE_DIR}/${NEW_NAME}" ]; then
  ( cd "${OBSIDIAN_BASE_DIR}" && ln -s "${REAL_NAME}" "${NEW_NAME}" )
  if [ "$?" -ne 0 ]; then
    echo "FAIL: ln -s returned non-zero"
    FAIL=1
  fi
fi

if [ -L "${OBSIDIAN_BASE_DIR}/${NEW_NAME}" ]; then
  LINK_TARGET=$(readlink "${OBSIDIAN_BASE_DIR}/${NEW_NAME}")
  if [ "${LINK_TARGET}" != "${REAL_NAME}" ]; then
    echo "FAIL: symlink target = '${LINK_TARGET}' (expected '${REAL_NAME}')"
    FAIL=1
  else
    echo "OK: symlink target = ${LINK_TARGET}"
  fi
else
  echo "FAIL: ${NEW_NAME} is not a symlink"
  FAIL=1
fi

# Verify both paths list identical immediate children.
POST_REAL_CHILDREN_HASH=$(hash_children "${OBSIDIAN_BASE_DIR}/${REAL_NAME}")
POST_NEW_CHILDREN_HASH=$(hash_children "${OBSIDIAN_BASE_DIR}/${NEW_NAME}")
echo "POST_REAL_CHILDREN_HASH=${POST_REAL_CHILDREN_HASH}"
echo "POST_NEW_CHILDREN_HASH =${POST_NEW_CHILDREN_HASH}"

if [ "${PRE_REAL_CHILDREN_HASH}" != "${POST_REAL_CHILDREN_HASH}" ]; then
  echo "FAIL: real dir contents changed during migration"
  FAIL=1
fi
if [ "${POST_REAL_CHILDREN_HASH}" != "${POST_NEW_CHILDREN_HASH}" ]; then
  echo "FAIL: symlink listing differs from real dir listing"
  FAIL=1
fi

# ---------- 3. update settings.json (atomic, with backup, root-owned -> needs sudo) ----------
echo "--- update settings.json (root-owned, using sudo) ---"
sudo cp -a "${SETTINGS_FILE}" "${BAK}"
if [ ! -f "${BAK}" ]; then
  echo "FAIL: backup not created at ${BAK}"
  FAIL=1
else
  echo "OK: backup at ${BAK}"
fi

TMP_SETTINGS="/tmp/t-ap2-s3-settings.tmp.$$"
python3 - "${SETTINGS_FILE}" "${TMP_SETTINGS}" "${NEW_NAME}" <<'PYEOF'
import json, sys
src, dst, new_name = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src, 'r', encoding='utf-8') as f:
    data = json.load(f)

cur = data.get('mcp_resources')
if not isinstance(cur, dict):
    cur = {}
obs = cur.get('obsidian')
if not isinstance(obs, dict):
    obs = {}
obs['vault_path'] = new_name
cur['obsidian'] = obs
data['mcp_resources'] = cur

with open(dst, 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False)
    f.write('\n')
print(f"WROTE_TMP {dst}")
PYEOF
if [ "$?" -ne 0 ] || [ ! -s "${TMP_SETTINGS}" ]; then
  echo "FAIL: python settings rewriter failed"
  FAIL=1
fi

if [ "${FAIL}" -eq 0 ]; then
  # Preserve original ownership/mode by writing via sudo cat to the destination
  # (mv would change ownership in a way the daemon may not accept).
  sudo bash -c "cat '${TMP_SETTINGS}' > '${SETTINGS_FILE}'"
  RC=$?
  rm -f "${TMP_SETTINGS}"
  if [ "${RC}" -ne 0 ]; then
    echo "FAIL: sudo write to settings.json returned ${RC}"
    FAIL=1
  else
    echo "OK: settings.json updated (root-owned, original perms preserved)"
  fi
fi

# Verify settings.json parses + has the new key.
python3 - "${SETTINGS_FILE}" "${NEW_NAME}" <<'PYEOF'
import json, sys
src, new_name = sys.argv[1], sys.argv[2]
with open(src, 'r', encoding='utf-8') as f:
    data = json.load(f)
assert isinstance(data.get('mcp_resources'), dict), "mcp_resources not object"
assert isinstance(data['mcp_resources'].get('obsidian'), dict), "mcp_resources.obsidian not object"
assert data['mcp_resources']['obsidian'].get('vault_path') == new_name, f"vault_path != {new_name}"
print(f"OK: settings.json contains mcp_resources.obsidian.vault_path={new_name}")
PYEOF
if [ "$?" -ne 0 ]; then
  echo "FAIL: settings.json verification failed"
  FAIL=1
fi

# Confirm root:root preserved and file readable.
echo "--- post-write stat ---"
stat -c "%U:%G %a %n" "${SETTINGS_FILE}"

# ---------- 4. post-migration REST API snapshot ----------
echo "--- post-migration vault snapshot ---"
POST_REST=$(curl -ks --max-time 10 -H "Authorization: Bearer ${REST_TOKEN}" "${REST_URL}/vault/" || true)
POST_FILE_COUNT=$(printf '%s' "${POST_REST}" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(len(d.get("files",[])))' 2>/dev/null || echo "0")
echo "POST_FILE_COUNT=${POST_FILE_COUNT}"
echo "POST_REST_BODY:"
printf '%s\n' "${POST_REST}"

if [ "${PRE_FILE_COUNT}" != "${POST_FILE_COUNT}" ]; then
  echo "FAIL: REST API file count changed (pre=${PRE_FILE_COUNT} post=${POST_FILE_COUNT})"
  FAIL=1
elif [ "${POST_FILE_COUNT}" = "0" ] || [ -z "${POST_FILE_COUNT}" ]; then
  echo "FAIL: REST API returned 0 files post-migration"
  FAIL=1
else
  echo "OK: REST API file count stable (${POST_FILE_COUNT})"
fi

# ---------- 5. final ----------
echo "=== T-AP2-S3 migration end @ $(date -u +%Y-%m-%dT%H:%M:%SZ) FAIL=${FAIL} ==="
exit "${FAIL}"
