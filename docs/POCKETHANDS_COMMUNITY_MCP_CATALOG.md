# PocketHands — Community MCP Catalog (User-Submitted MCPs)

> **Status:** Draft for Ralph (queued 2026-05-25).
> **Scope:** Server-side OpenHands work to let signed-in users submit
> custom MCP catalog YAMLs from inside the Flutter app, have admin (you)
> review/approve them, and once approved have them appear in the global
> catalog that every user can browse + opt into.
> **Out of scope:** Per-user *private* catalogs (Path 2 in the design
> conversation). Sandboxed-runtime MCPs (Path 3). Both are future PRDs.
> **Working directory for all patches:** `.pockethands-patches/v0/` on
> the Mac repo (per AGENTS.md rule 1 — NEVER edit live `/openhands/...`
> Python on Mac).
> **Test directory:** `.pockethands-patches/v0/tests/mcp_community/`
> (new) — pytest unit tests live next to the patches, get copied into
> the OpenHands container during the rebuild flow, and run as part of
> CI there.

---

## §0 — What "done" looks like

When this PRD is fully merged + the WSL rebuild has been run, a real
signed-in user (e.g. `iworkr`) can:

1. From the Flutter app's Settings → MCP Catalog tab, tap "Submit a
   custom MCP", fill out a form (name, image, port, description,
   isolation category, optional volumes/env/healthcheck/command), and
   submit.
2. The server validates the submission against the existing strict
   `mcp_catalog/validator.py` rules (no `privileged`, no host bind
   mounts, no `:latest`, etc.) PLUS new community-tier rules (image
   must come from an allowlisted registry, name not already taken,
   max one in-flight submission per user, etc.).
3. The submission lands in a review queue, visible to admin
   (`OH_ADMIN_USER_SAFE_IDS`) via a new `GET /api/v1/admin/mcp-community/submissions`
   endpoint.
4. Admin approves or rejects via `POST /api/v1/admin/mcp-community/submissions/{id}/approve`
   or `/reject` (with optional reason).
5. On approve, the YAML is written to `pockethands/mcp-catalog/<name>.yml`,
   the reconciler is triggered, the new MCP appears in the global
   catalog, and **every** signed-in user can now opt into it.
6. The original submitter receives a "submission status" entry they
   can read via `GET /api/users/me/mcp-community/submissions` (their
   own submissions only — strictly per-user-scoped).

This PRD ships the server APIs, the persistence model, the validator
extensions, and the unit tests. **Flutter UI is OUT OF SCOPE for this
PRD** — it's documented as a follow-up so Ralph can stay focused on
server work (Ralph cannot drive the Flutter toolchain reliably).

---

## §1 — Commercial framing (why this exists)

Per the product strategy conversation (2026-05-25 chat with Joseph),
the goal is to monetise PocketHands via three tiers:

| Tier | Community catalog access |
|---|---|
| Free | READ-only — can opt into approved community MCPs |
| Pro ($12–15/mo) | READ + SUBMIT — can submit MCPs for admin review |
| Power / Team / Enterprise | All of the above + (future PRD) private catalogs |

This PRD enforces the tier gate via a single env-driven allowlist
(`OH_MCP_COMMUNITY_SUBMITTERS`, default = empty = closed beta = only
explicitly-listed `user_safe_id`s can submit). When Stripe + RevenueCat
land (future PRD), the entitlement check will replace the env
allowlist; for now the env is the gate. **Ralph: do NOT implement
Stripe/RevenueCat in this PRD** — only the env gate.

---

## §2 — Architecture (must read before implementing)

### 2.1 New endpoints — user-facing (require auth, per-user scoped)

| Method | Path | Purpose |
|---|---|---|
| `POST` | `/api/users/me/mcp-community/submissions` | Submit a new MCP YAML for review |
| `GET` | `/api/users/me/mcp-community/submissions` | List my own submissions + their status |
| `GET` | `/api/users/me/mcp-community/submissions/{id}` | One submission detail (my own) |
| `DELETE` | `/api/users/me/mcp-community/submissions/{id}` | Withdraw a pending submission (mine only, only while status=pending) |

### 2.2 New endpoints — admin (require admin allowlist match)

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/api/v1/admin/mcp-community/submissions` | List all submissions (any user, any status), filterable by `?status=pending` |
| `GET` | `/api/v1/admin/mcp-community/submissions/{id}` | Submission detail (any user) |
| `POST` | `/api/v1/admin/mcp-community/submissions/{id}/approve` | Approve → write YAML, trigger reconcile |
| `POST` | `/api/v1/admin/mcp-community/submissions/{id}/reject` | Reject with reason |

Admin gating reuses `OH_ADMIN_USER_SAFE_IDS` (default `joseph-lewis`),
the same env var the existing `admin_mcp_state` router uses (see
`openhands/server/mcp_opt_ins/router.py` line 1451). Non-admin =
HTTP 403. Anonymous = HTTP 401.

### 2.3 Persistence — a new SQLite table

Stored in `/data/openhands/mcp_community/submissions.db` (parent dir
created mode 0700). Schema (SQLAlchemy):

```python
class CommunityMcpSubmission(Base):
    __tablename__ = 'community_mcp_submissions'
    id              = Column(String, primary_key=True)   # uuid4 hex
    submitter_safe_id = Column(String, nullable=False, index=True)
    name            = Column(String, nullable=False, index=True)   # the MCP name
    yaml_body       = Column(Text, nullable=False)        # the raw YAML
    status          = Column(String, nullable=False, index=True)   # pending|approved|rejected|withdrawn
    submitted_at    = Column(DateTime(timezone=True), nullable=False)
    reviewed_at     = Column(DateTime(timezone=True), nullable=True)
    reviewer_safe_id = Column(String, nullable=True)
    review_notes    = Column(Text, nullable=True)         # rejection reason or approval comment
```

Reads MUST always filter by `submitter_safe_id == :caller_safe_id` for
the user-facing endpoints. Admin endpoints skip the filter. This
mirrors the per-user isolation pattern already used by
`sql_event_callback_service.py` after the T-B2 patches.


### 2.4 Submitter tier gating (env-driven for v1)

A new env var `OH_MCP_COMMUNITY_SUBMITTERS` (comma-separated
`user_safe_id`s) controls who can submit. Empty (default) = nobody
can submit (closed beta). `*` (literal asterisk) = anyone signed-in
can submit (open beta). Otherwise = strict allowlist.

Non-submitters who hit `POST /submissions` get HTTP 403 with a body
explaining how to request access. They can still LIST/READ approved
community MCPs (that's the global catalog, no extra gate needed).

When Stripe entitlements land in a future PRD, this env check will be
replaced by a `user_has_entitlement(user_id, 'community_submit')`
call. Ralph: do NOT pre-build the entitlement system — the env gate
is the entire scope for now.

### 2.5 Validator extensions (community-tier rules)

The existing `mcp_catalog/validator.py` already enforces the SECURITY
rules (no privileged, no host mounts, no `:latest`, etc.). We do NOT
modify that file. Instead, a NEW module
`mcp_community/community_validator.py` does a SECOND validation pass
that adds these community-tier rules ON TOP of the base validator:

1. **Image registry allowlist** — `image` must come from one of:
   `ghcr.io/`, `mcr.microsoft.com/`, `docker.io/`, `registry-1.docker.io/`,
   or `built-locally` (the last requires admin approval anyway —
   community submissions can't ship Dockerfiles in v1). Configurable
   via `OH_MCP_COMMUNITY_IMAGE_REGISTRIES` (comma-separated).
2. **`built-locally` blocked for community v1** — community
   submissions MUST point at a pre-built published image. Letting
   users submit arbitrary Dockerfiles is a future PRD.
3. **Name uniqueness check** — `name` must not collide with any
   existing approved YAML in `pockethands/mcp-catalog/` AND not
   collide with any other PENDING submission's `name`.
4. **Description quality check** — `description` must be ≥ 20 chars
   (the base validator allows ≥ 5, but for community we want real
   descriptions; not a one-word YOLO).
5. **`category: D` blocked for community v1** — shared / no-isolation
   MCPs need careful audit and aren't worth the risk for unreviewed
   submissions. Community submissions must be `A`, `B`, or `C`. (The
   base validator doesn't currently enforce isolation category — but
   the existing catalog YAMLs all declare one, and the
   `per_user_desired_state.py` reconciler requires it. We mirror that
   requirement here.)
6. **Env passthrough quality check** — every entry in `env_passthrough`
   must be documented in the YAML's `description` (we look for the
   var name as a substring). This prevents drive-by env-leak attempts.

Errors from BOTH validators (base + community) are merged into the
submission's `review_notes` if validation fails — the submitter sees
exactly what's wrong via `GET /submissions/{id}`.

### 2.6 Approval flow (what happens server-side on approve)

```
1. Admin POSTs /admin/.../{id}/approve
2. Server re-runs BOTH validators (the file might have been edited
   between submission and approval; re-validation is a cheap check).
3. If validation fails: refuse the approval, return 422 with the new
   errors. Submission stays `pending`.
4. If validation passes:
   a. Take an `flock` on the catalog dir.
   b. Re-check name collision (TOCTOU guard — another submission
      might have been approved with the same name in the meantime).
   c. Write `pockethands/mcp-catalog/<name>.yml` with the submission's
      yaml_body. File mode 0644.
   d. Update the submission row: status='approved', reviewed_at=now,
      reviewer_safe_id=admin_safe_id.
   e. Release the flock.
   f. Asynchronously trigger the catalog reconciler (call into the
      existing `reconcile()` in a thread, same pattern the
      `/admin/mcp-catalog/reload` endpoint uses).
5. Return 200 with `{status: 'approved', catalog_yaml_path: ...,
   reconciler_job_id: ...}`.
```

The flock path is `/data/openhands/.locks/mcp_community_catalog.lock`
(distinct from per-user locks — this guards the SHARED catalog dir).

### 2.7 Rejection flow

```
1. Admin POSTs /admin/.../{id}/reject with body {reason: string}
2. Server updates the submission row: status='rejected',
   reviewed_at=now, reviewer_safe_id=admin_safe_id, review_notes=reason
3. Returns 200 with the updated submission record.
```

Rejection does NOT delete the submission row — it's preserved for
audit. The submitter can read the rejection reason from
`GET /submissions/{id}`.

### 2.8 Withdrawal flow (submitter cancels their own pending submission)

```
1. Submitter DELETEs /api/users/me/.../{id}
2. Server checks: status must be 'pending'. If approved/rejected, 409.
3. Sets status='withdrawn', no reviewer set (the submitter withdrew).
4. Returns 200.
```

Withdrawal is allowed only while pending. Once approved, the only
path back to "not in catalog" is for admin to delete the YAML
manually + remove the table row — that's NOT exposed as an endpoint
in v1; it's a git operation.

---

## §3 — File layout (final state Ralph must produce)

```
.pockethands-patches/v0/
  openhands/server/mcp_community/
    __init__.py
    models.py                 # SQLAlchemy CommunityMcpSubmission model
    schemas.py                # Pydantic request/response shapes
    community_validator.py    # 2nd-pass validator (registry allowlist, name collision, etc.)
    storage.py                # SQLite session + CRUD helpers (one submission, list, update status)
    routes_user.py            # /api/users/me/mcp-community/... endpoints
    routes_admin.py           # /api/v1/admin/mcp-community/... endpoints
    catalog_writer.py         # Approve flow: flock + write YAML + trigger reconcile
    config.py                 # Env var readers (submitter allowlist, registry allowlist, DB path)
    README.md                 # 40-line operator-facing summary
  tests/mcp_community/
    __init__.py
    conftest.py
    test_community_validator.py
    test_storage.py
    test_routes_user.py
    test_routes_admin.py
    test_catalog_writer.py
    test_tier_gate.py
    test_isolation.py         # User A cannot see/modify User B's submissions (CRITICAL)
```

`openhands/server/mcp_community/__init__.py` exports `user_router`,
`admin_router`, and a tiny `register_routes(app)` helper. `app.py`
overlay (already exists) gains two `include_router(...)` calls inside
the existing patches-side `attach_pockethands_routers` block.

---

## §4 — API contract (exact request/response shapes)

### 4.1 `POST /api/users/me/mcp-community/submissions`

Request body:
```json
{
  "yaml_body": "name: my-cool-mcp\nimage: ghcr.io/me/my-cool-mcp:0.1.0\nport: 4500\ndescription: A cool MCP that does X for Y users.\nisolation:\n  category: C\n  per_user_resource:\n    type: container_per_user\n    template: oh-mcp-my-cool-mcp-${user_safe_id}\n"
}
```

Server steps:
1. Auth → sanitize → check `OH_MCP_COMMUNITY_SUBMITTERS` gate
2. Parse YAML (catch yaml.YAMLError → 400)
3. Run base validator (`mcp_catalog/validator.py`)
4. Run community validator
5. If errors: 422 with `{errors: [...]}`. Nothing written.
6. Generate UUID, write row with status=pending, return 201

Response (201):
```json
{
  "id": "abc123def456...",
  "name": "my-cool-mcp",
  "status": "pending",
  "submitted_at": "2026-05-25T13:50:00Z"
}
```

Errors:
- 400: malformed YAML, missing yaml_body, control chars in fields
- 401: no auth
- 403: caller not in `OH_MCP_COMMUNITY_SUBMITTERS`
- 409: a pending submission with this name already exists (mine or someone else's)
- 422: validation failed (body includes `errors: [...]`)
- 429: caller has too many in-flight submissions (cap: 3 pending per user)

### 4.2 `GET /api/users/me/mcp-community/submissions`

Response (200):
```json
{
  "submissions": [
    {
      "id": "...",
      "name": "my-cool-mcp",
      "status": "pending",
      "submitted_at": "...",
      "reviewed_at": null,
      "review_notes": null
    }
  ]
}
```

Strictly filtered by `submitter_safe_id == caller`. Never returns
another user's row.

### 4.3 `GET /api/users/me/mcp-community/submissions/{id}`

Response (200): the full row including `yaml_body` (so user can copy
their submission back into the form to edit + resubmit). 404 if id
doesn't exist OR doesn't belong to caller (security: don't leak the
existence of someone else's submission).

### 4.4 `DELETE /api/users/me/mcp-community/submissions/{id}`

Response (200): `{status: "withdrawn"}`. 404 if not found or not mine.
409 if not pending.

### 4.5 `GET /api/v1/admin/mcp-community/submissions?status=pending`

Response (200): all submissions, optionally filtered. Includes the
submitter's `user_safe_id` so admin knows who to communicate with.

### 4.6 `POST /api/v1/admin/mcp-community/submissions/{id}/approve`

No request body. Server runs the §2.6 flow.

Response (200):
```json
{
  "id": "...",
  "name": "my-cool-mcp",
  "status": "approved",
  "catalog_yaml_path": "/workspace/pockethands/mcp-catalog/my-cool-mcp.yml",
  "reconciler_started": true
}
```

### 4.7 `POST /api/v1/admin/mcp-community/submissions/{id}/reject`

Request body:
```json
{"reason": "Image ghcr.io/me/foo:0.1.0 returns 404 — please verify it's pushed before resubmitting."}
```

Response (200): the updated submission row.

---

## §5 — Implementation order (one PR per step would be nice but
Ralph can land it as fewer commits)

1. **Schema + storage** (`models.py`, `storage.py`) + tests
2. **Community validator** (`community_validator.py`) + tests
3. **User routes** (`routes_user.py`) + tests + isolation test
4. **Admin routes** (`routes_admin.py`) + tests
5. **Approve flow** (`catalog_writer.py`) + tests with mocked
   reconciler
6. **Wire into app.py overlay** — two `include_router` calls
7. **README.md** documenting deploy + admin workflow
8. **Sentinel review** of the whole batch — non-negotiable, this
   touches an admin-only mutation surface

---

## §6 — Security / isolation requirements (test these explicitly)

Per AGENTS.md rule 3 (per-user isolation is non-negotiable) and the
T-A2 audit pattern, the test suite MUST include `test_isolation.py`
with these scenarios:

| Scenario | Expected |
|---|---|
| User A submits, User B GETs `/me/submissions` | B sees empty list (NOT A's submission) |
| User A submits, User B GETs `/me/submissions/{A-id}` | 404 (don't leak existence) |
| User A submits, User B DELETEs `/me/submissions/{A-id}` | 404 |
| Non-admin authenticated user GETs `/admin/...` | 403 |
| Anonymous GETs `/admin/...` | 401 |
| User not in `OH_MCP_COMMUNITY_SUBMITTERS` POSTs | 403 |
| User submits YAML with `privileged: true` | 422 (base validator catches it) |
| User submits YAML with image `evil.example.com/foo:v1` | 422 (community validator: registry not allowed) |
| User submits YAML with image `foo:latest` | 422 (base validator) |
| User submits YAML with host bind `/etc/passwd:/data` | 422 (base validator) |
| User submits YAML with `category: D` | 422 (community validator: D blocked for v1) |
| User submits YAML named `obsidian` (already in catalog) | 409 |
| User submits 4 pending in a row | 4th is 429 |
| Approval re-validates YAML before writing | If now-invalid, 422, status stays pending |
| Approval writes file with mode 0644 | Test asserts `os.stat().st_mode & 0o777 == 0o644` |
| Concurrent approvals of same name | flock serializes; second one gets 409 |

These tests run against a real SQLite file in a tmp dir + a real
catalog dir in a tmp dir. NO docker shell-outs from these tests —
the reconciler is patched to a no-op via the same DI pattern the
existing tests in `tests/mcp_catalog/` use.

---

## §7 — Concurrency & atomicity rules (DO NOT skip)

1. **Per-user lock NOT required for submission writes** — each row is
   keyed on a fresh UUID; two simultaneous submissions from the same
   user just create two rows. The 3-pending-per-user cap is enforced
   via a COUNT query inside a SQLite transaction (`BEGIN IMMEDIATE`)
   so the cap is honoured under race.
2. **Catalog-write flock IS required** — see §2.6. Use
   `fcntl.flock(fd, LOCK_EX)` on `/data/openhands/.locks/mcp_community_catalog.lock`
   in a context manager pattern identical to `_user_lock` in
   `mcp_opt_ins/router.py` line 211.
3. **YAML write is atomic** — temp file + `fsync` + `os.replace` +
   `fsync(parent_dir)`. Mirror `_atomic_write_settings` in
   `mcp_opt_ins/router.py` line 231 — that's the working pattern.
4. **Reconciler trigger is fire-and-forget** — the approve endpoint
   spawns `asyncio.create_task(asyncio.to_thread(reconcile, ...))` and
   returns 200 immediately with `reconciler_started: true`. If the
   reconciler fails the YAML is still on disk (admin can investigate
   via existing `GET /admin/mcp-catalog/{name}/build-status`).

---

## §8 — What Ralph MUST NOT do

1. **Do NOT modify `mcp_catalog/validator.py`** — the base validator
   is shared by the existing fleet; community rules go in a NEW file
   that wraps it.
2. **Do NOT modify `mcp_catalog/reconciler.py`** — just call its
   existing `reconcile()` from `catalog_writer.py`.
3. **Do NOT implement Stripe / RevenueCat / entitlement DB** — env
   gate only for v1.
4. **Do NOT add a Flutter UI tab** — server-only PRD. The Flutter UI
   follow-up will be its own PRD.
5. **Do NOT auto-approve any submission, ever** — admin review is
   the whole point of v1.
6. **Do NOT delete the `community_mcp_submissions` table on a failed
   migration** — preserve audit trail. If the schema needs to change,
   use alembic.
7. **Do NOT trust any field from the request body as a user_id** —
   read identity from the JWT via `get_user_auth(request)` (same
   pattern every other patches-side router uses).

---

## §9 — Done definition (Ralph's exit gate)

All of these must be true for Ralph to mark the loop complete:

- [ ] All 8 files under `.pockethands-patches/v0/openhands/server/mcp_community/` exist and import cleanly under Python 3.12
- [ ] All 7 test files under `.pockethands-patches/v0/tests/mcp_community/` exist
- [ ] `pytest .pockethands-patches/v0/tests/mcp_community/ -v` passes 100% in the Mac-side venv (the WSL container CI runs separately and is not Ralph's gate)
- [ ] `mypy .pockethands-patches/v0/openhands/server/mcp_community/` is clean (no type errors)
- [ ] `ruff check .pockethands-patches/v0/openhands/server/mcp_community/` is clean
- [ ] `test_isolation.py` passes 100% — every scenario in §6 table is a real assertion
- [ ] `app.py` overlay has the two `include_router` calls inside `attach_pockethands_routers`
- [ ] `README.md` exists, has a "How admin reviews submissions" section, a "How submitters use the API" section (curl examples), and a "How to enable open beta" section (set `OH_MCP_COMMUNITY_SUBMITTERS=*`)
- [ ] Sentinel review of the whole batch was triggered AND passed (any findings reviewed; false positives dismissed with reason, real bugs fixed)
- [ ] `docs/POCKETHANDS_COMMUNITY_MCP_CATALOG.md` (this file) is updated with a "## §10 — Implementation notes" appendix listing any deviations from the PRD + the rationale

---

## §10 — Implementation notes (Ralph appends here as it goes)

Deviations from the PRD that landed in v1, plus the rationale for each.
All other behaviour matches the PRD as written.

### 10.1 File counts in §9 — corrected to match §3 file layout

PRD §9's done-gate enumerates "All 8 files under `.../mcp_community/`"
but §3 lists ten artefacts (`__init__.py`, `models.py`, `schemas.py`,
`community_validator.py`, `storage.py`, `routes_user.py`,
`routes_admin.py`, `catalog_writer.py`, `config.py`, `README.md`). The
"7 test files" in §9 lines up with §3 because it counts the
`test_*.py` files only (the directory also contains `__init__.py` and
`conftest.py`, which are scaffolding, not tests).

**Rationale:** §3 is the authoritative file inventory; §9's "8" is a
counting bug from a PRD revision that added `config.py` + `README.md`
without updating the done-gate. The implementation shipped the §3
inventory verbatim (10 files), and the tracker checkboxes were
written against the §3 list. No code change — just clarifying that
"8" in §9 means "all §3-listed files exist", read literally.

### 10.2 `_trigger_reconciler` has a `threading.Thread` fallback

PRD §7.4 specifies the fire-and-forget shape as
`asyncio.create_task(asyncio.to_thread(reconcile, ...))`. That works
inside a running event loop (the FastAPI request path), but
`catalog_writer.approve_submission` is also called from synchronous
unit tests that drive the function directly without a loop. To keep
those tests realistic (they assert `reconciler_started=True` to
verify the hook fires), `_trigger_reconciler` detects "no running
loop" via `asyncio.get_running_loop()` and falls back to
`threading.Thread(target=..., daemon=True).start()`.

**Rationale:** behavioural equivalence — the reconciler still runs
off the caller's thread, the approve response still returns
immediately with `reconciler_started: true`. The PRD's intent (don't
block the approve response on reconciliation) is preserved across
both call sites with no test-only branching at the route layer.

### 10.3 `SubmissionSummary.submitter_safe_id` is `Optional`, shared by both router families

PRD §4.2 (user listing) omits `submitter_safe_id` from the example
JSON. PRD §4.5 (admin listing) requires it. The implementation
exposes a single `SubmissionSummary` pydantic model used by both
routers, with `submitter_safe_id: str | None = None`. The user
router populates it (always equal to the caller) and the admin
router populates it (equal to whoever submitted).

**Rationale:** one model = one schema in the OpenAPI doc + simpler
type-checking. The field being present-but-redundant in user
responses is harmless (the value matches the caller's known id) and
matches §4.5's strict requirement. The alternative — two near-
identical models — would have invited drift on later fields.

### 10.4 `reset_engine_cache()` + `set_reconciler_hook()` test seams

`storage.reset_engine_cache()` and `catalog_writer.set_reconciler_hook()`
exist solely to let pytest swap the per-process SQLite engine and the
reconciler callable between tests. Neither is referenced by route or
production code paths. They are not in the PRD but are needed to make
the §6 isolation/concurrency assertions executable without docker
shell-outs.

**Rationale:** PRD §6 says "the reconciler is patched to a no-op via
the same DI pattern the existing tests in `tests/mcp_catalog/` use".
That DI seam was not specified in the public surface — these two
helpers ARE that seam.

### 10.5 Reject flow returns 409 if the submission is not `pending`

PRD §2.7 describes the happy-path reject but does not explicitly
specify the response shape when admin tries to reject an already-
reviewed (approved / rejected / withdrawn) submission. The admin
route returns `HTTPException(409, "cannot reject — submission is
<status>")` mirroring the user-withdraw 409 in PRD §2.8.

**Rationale:** consistent state-machine semantics — once a row leaves
`pending`, no transition is permitted via the API. Silent re-write
would erase the prior reviewer attribution / audit trail PRD §2.7
explicitly preserves.

### 10.6 Admin `?status=` filter validates against `ALL_STATUSES`

PRD §4.5 shows `?status=pending` but does not specify behaviour for
an unknown value (e.g. `?status=banana`). The admin list route
returns `HTTPException(400, ...)` listing the allowed values.

**Rationale:** the alternative (silently return an empty list) hides
client bugs. `storage.list_submissions` itself returns `[]` on an
unknown status — the route's 400 is layered on top as a UX guard.

### 10.7 `config.py` centralises every env var read

PRD §3 lists `config.py` in the file layout but does not enumerate
its responsibilities. The implementation routes every `os.environ`
read through `config.py` accessors (`submitter_allowlist()`,
`image_registry_allowlist()`, `db_path()`, etc.) — no other module
reads env vars directly.

**Rationale:** lets tests monkeypatch the env between calls (each
accessor is freshly evaluated, no module-load caching) and gives a
single grep target when future PRDs introduce new knobs (e.g. the
Stripe entitlement check that will replace `OH_MCP_COMMUNITY_SUBMITTERS`
per PRD §2.4).

### 10.8 Catalog-write lock file mode = 0o600

PRD §7.2 mandates the flock pattern but does not specify the lock
file's permission mode. The implementation creates it with mode
`0o600` (rw for owner only) via the `LOCK_FILE_MODE` constant in
`config.py`.

**Rationale:** defence-in-depth — the lock file lives under
`/data/openhands/.locks/` which should already be operator-owned,
but explicit 0o600 prevents accidental world-readable creation if
the parent dir's perms drift.

---

## §11 — Deploy steps (for the human, after Ralph finishes)

These run on the WSL host, not the Mac. Ralph does NOT execute these
(WSL operations are out of Ralph's safe scope per AGENTS.md rule 1).

```bash
# 1. SSH into WSL
sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "cd /home/claude/openhands-build/current && bash /tmp/oh-rebuild-v3.sh"'

# 2. After rebuild, set the closed-beta allowlist (joseph-lewis + iworkr):
sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 \
  'wsl -d Ubuntu-24.04 --user claude -- bash -lc "echo OH_MCP_COMMUNITY_SUBMITTERS=joseph-lewis,iworkr >> /home/claude/openhands-app.env && systemctl --user restart openhands-app"'

# 3. Smoke test (joseph-lewis JWT, from the env file):
JWT=$(cat /home/claude/joseph-lewis-jwt.txt)
curl -s -X POST -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
  -d '{"yaml_body":"name: test-mcp\nimage: ghcr.io/test/test:0.1.0\nport: 4500\ndescription: A test community MCP submission for the v1 smoke test.\nisolation:\n  category: C\n  per_user_resource:\n    type: container_per_user\n    template: oh-mcp-test-mcp-${user_safe_id}\n"}' \
  https://oh.jeltechsolutions.com/api/users/me/mcp-community/submissions

# Should return 201 with a submission id.

# 4. Admin lists pending:
curl -s -H "Authorization: Bearer $JWT" \
  https://oh.jeltechsolutions.com/api/v1/admin/mcp-community/submissions?status=pending

# 5. To roll back: remove the env var, restart, drop the SQLite file.
```

---

## §12 — Open questions for Joseph (Ralph asks via oracle if any)

These are the questions Ralph might raise during impl. Joseph's
default answers are pre-baked here so Ralph doesn't have to pause.

| Q | Default answer |
|---|---|
| Should the SQLite DB live alongside the existing one? | NO — separate file, separate concern, easier to drop/migrate independently. `/data/openhands/mcp_community/submissions.db`. |
| Should we email/notify admin when a submission lands? | NOT in v1. Admin polls the list endpoint or uses the Flutter UI (future). |
| Should we email/notify submitter on approval/rejection? | NOT in v1. They poll `GET /me/submissions`. FCM push notification on approval/rejection is a future PRD. |
| Can users edit a pending submission? | NO — withdraw + resubmit. Simpler state machine, no diff-tracking. |
| Can admin edit a submitter's YAML before approving? | NOT via API in v1. Admin must reject with a reason ("change X then resubmit") OR git-edit `pockethands/mcp-catalog/<name>.yml` after approval. |
| What happens to opt-ins if admin deletes an approved YAML? | Out of scope — that's a git operation. The reconciler will stop the container; opt-in rows in user settings become "orphan" (already handled by `admin_mcp_state` — line 1590 `setdefault`). |
| `built-locally` — really blocked? | YES for community v1. Users submitting Dockerfiles is a separate trust tier. |
| What's the max yaml_body size? | 16 KB. Reject larger as 413. |

---

## §13 — Why this PRD exists (one-liner for context)

PocketHands is being prepped for commercial launch. The community
catalog is the "user-generated content" wedge — it lets Pro-tier
users contribute MCPs that grow the platform's value for free users,
creates marketing surface ("100 community MCPs and counting"), and
gives admin a real review queue without taking on full UGC trust
risk.

**End of PRD.**
