# Community MCP Catalog — Operator README

This subsystem lets signed-in users submit custom MCP catalog YAMLs for
admin review. Approved submissions land in
`pockethands/mcp-catalog/<name>.yml` and become available to every
signed-in user via the existing catalog reconciler. See
`.ralph/prd.md` (PocketHands Community MCP Catalog) for the full spec.

Mount points:

- `user_router`  → `/api/users/me/mcp-community/...`
- `admin_router` → `/api/v1/admin/mcp-community/...`

Both are wired in the `app.py` overlay's `attach_pockethands_routers`
block via `register_routes(app)`.

## Environment variables

| Var | Default | Purpose |
|---|---|---|
| `OH_MCP_COMMUNITY_SUBMITTERS` | empty (closed beta) | Comma-separated `user_safe_id`s allowed to POST submissions. `*` = anyone signed-in. |
| `OH_MCP_COMMUNITY_IMAGE_REGISTRIES` | `ghcr.io/,mcr.microsoft.com/,docker.io/,registry-1.docker.io/` | Allowed `image:` prefixes. |
| `OH_MCP_COMMUNITY_DB_PATH` | `/data/openhands/mcp_community/submissions.db` | SQLite file (parent dir created mode 0700). |
| `OH_MCP_COMMUNITY_CATALOG_DIR` | `/workspace/pockethands/mcp-catalog` | Where approved YAMLs are written. |
| `OH_MCP_COMMUNITY_LOCKS_DIR` | `/data/openhands/.locks` | flock file for the shared catalog dir. |
| `OH_ADMIN_USER_SAFE_IDS` | `joseph-lewis` | Comma-separated `user_safe_id`s allowed to call the admin endpoints. |

Per-user cap: max 3 pending submissions per user. Max `yaml_body`
size: 16 KB (returns 413 over).

## How to enable open beta

To open the submission endpoint to every signed-in user (no allowlist
gate, anyone with a valid JWT can POST), set the submitter env var to
the literal asterisk and restart the server:

```bash
export OH_MCP_COMMUNITY_SUBMITTERS='*'
systemctl --user restart openhands-app
```

Closed-beta is the default — if the env var is unset or empty, all
`POST /submissions` calls return 403 regardless of who is signed in.
A specific allowlist looks like `OH_MCP_COMMUNITY_SUBMITTERS=joseph-lewis,iworkr`.
Admin review is independent of this gate — admins approve/reject
whether the submitter is on the allowlist or not (the gate only guards
the create-submission write path).

## How submitters use the API

All examples assume `$JWT` holds a valid bearer token and
`$BASE` is the server origin (e.g. `https://oh.jeltechsolutions.com`).

Submit a new MCP YAML for review:

```bash
curl -X POST -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
  -d '{"yaml_body":"name: my-cool-mcp\nimage: ghcr.io/me/my-cool-mcp:0.1.0\nport: 4500\ndescription: A cool MCP that does X for Y users.\nisolation:\n  category: C\n  per_user_resource:\n    type: container_per_user\n    template: oh-mcp-my-cool-mcp-${user_safe_id}\n"}' \
  $BASE/api/users/me/mcp-community/submissions
# 201 → {"id":"...","name":"my-cool-mcp","status":"pending","submitted_at":"..."}
```

List my submissions and their status:

```bash
curl -H "Authorization: Bearer $JWT" \
  $BASE/api/users/me/mcp-community/submissions
```

Read one submission (includes the original `yaml_body` so you can
copy it back into the form to edit + resubmit):

```bash
curl -H "Authorization: Bearer $JWT" \
  $BASE/api/users/me/mcp-community/submissions/$ID
```

Withdraw a pending submission (only allowed while status=pending —
once approved or rejected the row is preserved for audit and returns
409):

```bash
curl -X DELETE -H "Authorization: Bearer $JWT" \
  $BASE/api/users/me/mcp-community/submissions/$ID
# 200 → {"status":"withdrawn"}
```

Common errors:

- 401 — no auth
- 403 — caller is not in `OH_MCP_COMMUNITY_SUBMITTERS` (closed beta)
- 409 — a pending submission with this name already exists
- 413 — `yaml_body` exceeds 16 KB
- 422 — validation failed; response body has `errors: [...]`
- 429 — caller already has 3 pending submissions

Validation runs the base `mcp_catalog/validator.py` rules
(no `privileged`, no host bind mounts, no `:latest`, etc.) plus the
community rules: image must come from an allowlisted registry,
`built-locally` is blocked, name must be unique across the approved
catalog AND all other pending submissions, description must be ≥ 20
chars, isolation category must be A/B/C (D is blocked for v1), and
every `env_passthrough` var must appear in the description text.

## How admin reviews submissions

Admin endpoints live under `/api/v1/admin/mcp-community/`. The caller's
`user_safe_id` must be in `OH_ADMIN_USER_SAFE_IDS` (default
`joseph-lewis`). Anonymous → 401, signed-in non-admin → 403.

List all submissions (optionally filtered by status — values are
`pending`, `approved`, `rejected`, `withdrawn`):

```bash
curl -H "Authorization: Bearer $JWT" \
  "$BASE/api/v1/admin/mcp-community/submissions?status=pending"
```

Read the full submission, including `yaml_body` and the submitter's
`user_safe_id`:

```bash
curl -H "Authorization: Bearer $JWT" \
  $BASE/api/v1/admin/mcp-community/submissions/$ID
```

Approve — re-runs both validators, takes an `flock` on the catalog
dir, writes `<name>.yml` atomically (mode 0644), updates the row to
`status=approved`, and fires the catalog reconciler in a background
thread:

```bash
curl -X POST -H "Authorization: Bearer $JWT" \
  $BASE/api/v1/admin/mcp-community/submissions/$ID/approve
# 200 → {"id":"...","name":"...","status":"approved",
#        "catalog_yaml_path":"/workspace/pockethands/mcp-catalog/<name>.yml",
#        "reconciler_started":true}
```

If re-validation fails (e.g. the registry allowlist tightened since
submission), approve returns 422 and the row stays `pending` — fix
the underlying issue (env or YAML), then retry.

Reject with a reason — the row stays in the DB for audit; the
submitter sees the reason via `GET /me/submissions/{id}`:

```bash
curl -X POST -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
  -d '{"reason":"Image ghcr.io/me/foo:0.1.0 returns 404 — please verify it is pushed before resubmitting."}' \
  $BASE/api/v1/admin/mcp-community/submissions/$ID/reject
```

Roll-back / removal: there is no API to un-approve a submission in
v1. To remove an approved MCP, `git rm pockethands/mcp-catalog/<name>.yml`,
let the reconciler tear down the containers, and (optionally) drop
the row from `submissions.db` if you want to allow the same name to
be resubmitted. The same audit row is preserved otherwise.
