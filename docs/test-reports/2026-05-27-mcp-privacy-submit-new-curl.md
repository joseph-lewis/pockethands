# T-MP-45 — Submit-New curl smoke (DEFERRED to Joseph)

**PRD:** MCP_PRIVACY_AND_ISOLATION · Phase 6 / AC-SUB-2 · **Date:** 2026-05-27
**Companion to:** `2026-05-27-mcp-privacy-smoke.md` (kept ≤120 lines; this is its
T-MP-45 "Appendix B"). **Audience:** Joseph — run this against a deployed server.

## Why DEFERRED (not run in-loop)

The live POST→201→GET round-trip needs a running OpenHands server plus a real
authenticated identity. Neither is reachable from the Ralph loop on this Mac
(`curl localhost:3000/api/users/me/mcp-community/submissions` → connection
refused / `000`; backend is WSL-only per AGENTS.md rule 1). Per Joseph's
standing E2E policy, the live curl is Joseph's step. The **contract** and a
**valid payload** were verified in-loop by reading production code — facts below
are copied verbatim from the overlay, not invented.

## Contract verified in-loop (read from the overlay)

Source: `.pockethands-patches/v0/openhands/server/mcp_community/routes_user.py`
(`submit`, `list_my_submissions`) + `schemas.py` + `config.py`.

- **POST** `/api/users/me/mcp-community/submissions`
  - Body: JSON `{"yaml_body": "<catalog YAML>"}` (`SubmitRequest`, `extra='forbid'`,
    `yaml_body` `min_length=1`). Any other key → 422.
  - Gate: `can_submit(user_safe_id)` — caller's `user_safe_id` must be in
    `OH_MCP_COMMUNITY_SUBMITTERS` (CSV; `*` = any signed-in user; empty = closed
    beta → **403**), OR hold the `community_submit` billing entitlement, OR be in
    `OH_MCP_COMMUNITY_SUBMITTERS_FALLBACK`. Body >16 KB → **413**. No identity → **401**.
  - Both-pass validator (base + community): image must start with an allowlisted
    registry prefix (`ghcr.io/`, `mcr.microsoft.com/`, `docker.io/`,
    `registry-1.docker.io/`); `built-locally` forbidden for v1; `description` ≥20
    chars; `isolation.category` ∈ {A,B,C} (D blocked); name not already taken.
    Any failure → **422** `{"detail": {"errors": [...]}}`.
  - Success → **201** `{"id","name","status":"pending","submitted_at"}`.
- **GET** `/api/users/me/mcp-community/submissions` → `{"submissions": [SummaryRow…]}`
  scoped to the caller only (no cross-user rows). Each row omits `yaml_body`.
- **GET** `/api/users/me/mcp-community/submissions/{id}` → detail row **with** `yaml_body`.

**Authored tests covering this exact flow** (run in Joseph's venv via
`pytest .pockethands-patches/v0/tests/mcp_community/test_routes_user.py`):
`test_submit_happy_path_returns_201`, `test_list_my_submissions_returns_only_mine`
(POST then GET-retrievable + isolation), `test_submit_requires_auth` (401),
`test_submit_blocked_when_not_in_allowlist` (403),
`test_submit_rejects_oversized_yaml` (413),
`test_submit_returns_422_on_validation_failure` (422).

## Valid payload (passes both validator passes)

Mirrors the `valid_yaml` fixture in `tests/mcp_community/conftest.py`:

```yaml
name: my-cool-mcp
image: ghcr.io/me/my-cool-mcp:0.1.0
port: 4500
description: A cool MCP that does X for Y users in a useful way.
isolation:
  category: C
  per_user_resource:
    type: container_per_user
    template: oh-mcp-my-cool-mcp-${user_safe_id}
```

## Reproduction (run against a deployed server)

```bash
# Joseph: $BASE = deployed server; $JWT = an authenticated identity whose
#         user_safe_id is in OH_MCP_COMMUNITY_SUBMITTERS (or set it to '*').
YAML='name: my-cool-mcp
image: ghcr.io/me/my-cool-mcp:0.1.0
port: 4500
description: A cool MCP that does X for Y users in a useful way.
isolation:
  category: C
  per_user_resource:
    type: container_per_user
    template: oh-mcp-my-cool-mcp-${user_safe_id}'

# 1) POST → expect 201 with id/name/status=pending. Capture the new id.
ID=$(jq -nc --arg y "$YAML" '{yaml_body:$y}' \
  | curl -s -X POST -H "Authorization: Bearer $JWT" \
         -H 'Content-Type: application/json' --data @- \
         "$BASE/api/users/me/mcp-community/submissions" \
  | tee /tmp/submit-201.json | jq -r '.id')
jq -e '.status=="pending" and .name=="my-cool-mcp" and (.id|length>0)' /tmp/submit-201.json

# 2) GET list → the new id must be retrievable (and scoped to this caller).
curl -s -H "Authorization: Bearer $JWT" \
     "$BASE/api/users/me/mcp-community/submissions" \
  | jq -e --arg id "$ID" 'any(.submissions[]; .id==$id and .name=="my-cool-mcp")'

# 3) GET detail → echoes yaml_body.
curl -s -H "Authorization: Bearer $JWT" \
     "$BASE/api/users/me/mcp-community/submissions/$ID" \
  | jq -e '.yaml_body | test("name: my-cool-mcp")'

# 4) No auth → 401.
curl -s -o /dev/null -w '%{http_code}\n' \
     "$BASE/api/users/me/mcp-community/submissions"   # expect 401
```

**PASS** = step 1 returns 201 (jq `-e` exits 0), step 2 finds the id, step 3
echoes the body, step 4 prints `401`. **If step 1 returns 403**, the caller's
`user_safe_id` is not allowlisted — set `OH_MCP_COMMUNITY_SUBMITTERS` and retry
(closed-beta gate, working as designed).
