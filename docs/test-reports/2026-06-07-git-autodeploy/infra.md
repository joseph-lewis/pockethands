# T-G1 — Existing infra audit & reuse decisions (Git-Push Auto-Deploy PRD)

> **Task:** T-G1 — Read & document existing infra: webhook patterns
> (`tier_webhook.py`, `push/notify_routes.py`, the two `tests/push/test_inbound_*`),
> the manual deploy path (`web_deploy.py`), git provider auth/token resolution,
> and the `WebSiteRecord` model. Decide reuse points.
>
> **Date:** 2026-06-07 · **Iter:** iter-001 · **Branch:** `ralph/20260607-211432`
>
> All paths below are under the server overlay root
> `.pockethands-patches/v0/` unless noted. This doc is **read-only research** —
> no code changed in this iteration. It is the map every later task (T-G2…T-G7)
> builds against, so it pins exact files, symbols, and the **reuse-don't-reinvent**
> calls the guardrails (rule 4) and PRD §10 demand.

---

## 0. TL;DR — what to reuse, what to add

| New work | Reuse from | Notes |
|---|---|---|
| `GitConnection` model + per-user store (T-G2) | `routes/web_registry.py` (`WebRegistry` / `WebSiteRecord`) | Same FS layout `<root>/<user_id>/<slug>.json`, owner-scoped `get`/`delete`, global uniqueness scan. Mirror it for connections keyed by `(provider, repo_id, branch)`. |
| Shared `run_deploy(...)` (T-G3) | `routes/web_deploy.py::_run_deploy` + `routes/web_build_flow.py::run_web_deploy_job` | **There is NO `run_deploy()` today** — extract one from the existing `_run_deploy` coroutine (see §3). |
| Inbound endpoint HMAC verify (T-G4, GitHub) | `billing/stripe_webhook.py::verify_signature` + `_IdempotencyLRU` | Constant-time HMAC-SHA256, timestamp tolerance, replay LRU. GitHub uses `X-Hub-Signature-256` = `sha256=<hex>` over the raw body (no `t.` prefix — see §4). |
| Inbound endpoint secret check (T-G4, GitLab) | `push/notify_routes.py::fire_webhook` + `_webhook_candidate_digest` | GitLab sends `X-Gitlab-Token: <secret>` (a flat shared token, not a body HMAC). Hash + `hmac.compare_digest` against the stored hash, exactly like the notify `/hook` path. |
| Per-user isolation enforcement + test (T-G4) | `push/tests/.../test_inbound_webhooks_isolation.py` + `web_registry` owner-scoping | Dispatch/deploy `user_id` comes from the **connection ROW**, never the body/JWT. Forge test → 403/no-op. |
| Clone with user token (T-G3/T-G5/T-G6) | `web_deploy.py::_default_build_deps._clone` + `_resolve_token` | GitHub: `https://<TOKEN>@github.com/...`; GitLab: `https://oauth2:<TOKEN>@gitlab.com/...`. Token only ever in the clone URL — never logged. |
| GitHub App installation-token mint (T-G5) | **NEW** — feed it through the existing `TokenResolver` seam | App JWT (private key) → `POST /app/installations/{id}/access_tokens`. Additive; the clone path already accepts whatever token the resolver returns. |
| Request schemas / anti-smuggle (T-G2/T-G4/T-G8) | `extra="forbid"` Pydantic pattern used everywhere | A client can never smuggle a `user_id`; identity is JWT (app) or row (webhook). |

---

## 1. Webhook patterns

### 1.1 `billing/tier_webhook.py` (Stripe inbound, HMAC-SHA256)

The canonical **verify-first → parse → idempotency → dispatch → 200** shape:

```python
raw_body = await request.body()                # 1. raw bytes BEFORE any parse
verify_signature(payload=raw_body,             # 2. HMAC verify FIRST (raise→400)
                 signature_header=..., secret=...)
event = json.loads(raw_body.decode())          # 3. parse only after verify
if not _idempotency.check_and_mark(event_id):  # 4. replay dedupe → 200 "duplicate"
    return {'status': 'duplicate', ...}
await asyncio.to_thread(dispatch_event, event) # 5. side effect off the event loop
return {'status': 'ok', ...}
```

Reuse points for T-G4:
- **`verify_signature` / `_IdempotencyLRU` live in `billing/stripe_webhook.py`** and are
  imported (not re-implemented) by `tier_webhook.py` — "import generic security
  machinery rather than re-write security-critical code." Do the same for the git
  hook: import the HMAC primitive, don't roll a new one.
- **Idempotency** = a TTL-bounded LRU keyed by the event id. For the git hook, key it
  by the **delivery id** (`X-GitHub-Delivery` / GitLab's `X-Gitlab-Event-UUID`) per
  connection (PRD §3.3 "Idempotency").
- **Signature mismatch → 400/401, never reveal which check failed.**

### 1.2 `push/notify_routes.py` inbound `/hook/{webhook_id}` (secret-hash compare)

The second inbound pattern — a **hashed shared secret**, not a body HMAC. This is the
closest analogue for **GitLab's `X-Gitlab-Token`** (a flat token GitLab echoes back):

```python
row = _resolve_webhook_row(session_factory, webhook_id)     # 404 if unknown
if revoked: 401
candidate = _webhook_candidate_digest(request)              # SHA-256 of presented secret
if candidate is None or not hmac.compare_digest(candidate, secret_hash):  # constant-time
    raise HTTPException(401, "invalid webhook secret")
if not _check_webhook_fire_rate(webhook_id): 429            # per-hook rate limit
... dispatch bound to ROW's user_id ...                     # 202 fast return
```

Reuse points:
- **`hmac.compare_digest`** for constant-time comparison (both legs).
- **`hash_api_key` (`push/models.py`)** — secrets stored **hashed only**; plaintext
  shown once. Mirror for per-connection `webhook_secret`.
- **Identity from the ROW, never the request** — `user_id` is the webhook's owner
  regardless of any active JWT. This is the isolation backbone for T-G4 (a forged
  event can only ever touch the connection owner's sites).
- **202 fast-return + `asyncio.to_thread` for the side effect** — never block the
  webhook on the build (PRD §3.3 step 6, §10).
- **Per-hook rate limiting** (`_check_webhook_fire_rate`) — directly reusable shape
  for the PRD §5.6 push-spam guard (cap per-minute/concurrent deploys per user).

### 1.3 The inbound webhook test suite (the style to match)

`tests/push/test_inbound_webhooks_*.py` (4 files) is the **test template** for T-G4:

- **`_secret_hygiene.py`** — plaintext secret returned exactly once on create/rotate,
  never on list, never stored (full-row scan, not just the hash column). The
  rotate-invalidates-old test proves "shown once" has teeth (old secret → 401).
- **`_isolation.py`** — the cross-user matrix:
  1. dispatch bound to row owner even when the live JWT is another user / no JWT;
  2. two users, two webhooks → each secret pushes only to its owner; cross-fire → 401;
  3. B cannot list/revoke/rotate A's webhook → clean **404 (never 403/leak)**, A's row
     untouched.
- **`_fire.py`** / **`_management.py`** — the per-slice happy paths + CRUD.

Test harness conventions to copy verbatim (they keep tests Mac-runnable, no Firebase):
`pytest.importorskip('fastapi'/'sqlalchemy')`; a `_FakeUserAuth` monkeypatched onto the
route module; a real SQLite session factory from `make_engine/init_db/make_session_factory`;
a `_RecordingDispatcher` spy; `app.dependency_overrides[...]` for the session/dispatcher.

**Guardrail T-G4 (write EARLY):** the cross-user forge → 403 test. Build it the way
`_isolation.py` builds invariant 2 — a connection owned by user A whose secret/event
targets user B's `site_slug` must be rejected and must dispatch nothing.

---

## 2. The manual deploy path (`routes/web_deploy.py` + `web_build_flow.py`)

Today's flow is **app-triggered only** (confirmed — matches PRD §0):

```
POST /api/v1/web/deploy  (WebDeployBody: repo, gitProvider, ref?, moduleDir?, slug?)
  → _require_user_id(request)            # JWT sub only; body extra="forbid"
  → _site_registry.allocate_slug(...)    # reuse slug for same-user redeploy
  → per-user 1-in-flight cap (429)
  → WebDeployJob(deploy_id, user_id, repo, git_provider, slug, ref, module_dir)
  → _deploy_registry.register(state)
  → token = _resolve_token(user_id, provider)
  → asyncio.ensure_future(_run_deploy(state, token))   # background; returns 202-ish now
  → {deployId, slug, status}
```

`_run_deploy(state, token)` (web_deploy.py:376) is the **build driver**:
- acquires the bounded `_deploy_registry.sema` (max concurrent builds);
- `deps = _make_build_deps(token)`;
- `await asyncio.to_thread(run_web_deploy_job, state.job, deps, emit=_emit)`;
- on `READY` → `_persist_site_record(job)` writes the `WebSiteRecord`;
- always `_deploy_registry.finish(state)` + sets `state.done`.

`run_web_deploy_job(job, deps, *, emit)` (`web_build_flow.py:575`) is the **pure,
never-raises** stage machine: clone → detect → build → publish, recording per-stage
timings, capturing every failure into the job. SSE is layered on top by the router.

### Reuse decision — T-G3 `run_deploy(...)`

**There is no `run_deploy()` function yet.** The PRD/guardrails reference it as if the
dedup PRD created it; in the current tree the shared callable to extract is **the body
of `_run_deploy` + the `WebDeployJob` construction in `web_deploy_start`**. T-G3 should:

1. Factor a single `run_deploy(site_slug, repo, ref, *, trigger="manual"|"git_push", actor)`
   that builds the `WebDeployJob`, runs it under the same `_deploy_registry` semaphore +
   per-user in-flight cap, and persists the `WebSiteRecord` on success — **one build
   implementation**, no fork (PRD §3.4, §10).
2. Make `POST /web/deploy` (manual) and the new webhook (git_push) both call it.
3. Add `trigger` + `actor` as **new optional params with manual-preserving defaults**, and
   regression-test that the manual path is byte-unchanged (PRD T-G3 acceptance).
4. The webhook variant passes an explicit commit SHA as `ref` and **reuses the existing
   slug** (TTL resets) — same URL, exactly like the manual redeploy.

`WebDeployJob` fields available for the webhook path: `deploy_id, user_id, repo,
git_provider, slug, ref, module_dir` (+ result/timing fields). The pushed commit maps to
`ref`. `last_deployed_commit` / `last_deploy_status` for the connection (PRD §3.1) are
**new** fields that live on `GitConnection`, updated as the job progresses.

---

## 3. Git provider auth / token resolution

- **Seam:** `configure_web_deploy(token_resolver=...)` (`web_deploy.py:84`), called once
  in the app factory: `app_server/app.py:487 → _configure_web_deploy(token_resolver=_apk_token_resolver)`.
  **The web deploy path reuses the APK path's per-user token resolver** — PRD §2.1's
  "do not add a second token store" rule. Honor this for git-autodeploy too.
- **Type:** `TokenResolver = Callable[[str, str], Optional[str]]` → `(user_id, provider) →
  that user's OWN git token`. User A can never clone user B's private repo because the
  token is resolved from A's identity server-side.
- **Clone auth form** (`_default_build_deps._clone`, web_deploy.py:787):
  - GitHub: `https://<TOKEN>@github.com/<repo>.git`
  - GitLab: `https://oauth2:<TOKEN>@gitlab.com/<repo>.git`
  - The token lives **only in the clone URL** — never logged, never passed into the build
    container. `git clone --depth 1 [--branch <ref>]`.
- **Default REST client** (`_default_detect_client`) hits GitHub/GitLab REST with the
  caller's bearer token (tree/languages/contents). Useful reference for T-G5/T-G6 repo &
  branch listing.

### Reuse decision — provider auth (T-G5 GitHub App, T-G6 GitLab)

- **GitLab (T-G6):** the existing user OAuth token already flows through the resolver →
  reuse it directly for both creating the project hook (`POST /projects/:id/hooks`) and
  the clone. Per-connection `token` (the `X-Gitlab-Token` shared secret) is generated
  server-side and stored hashed (mirror `webhook_secret`).
- **GitHub (T-G5):** the App model needs a **NEW** token source — mint a short-lived
  **installation access token** per deploy (App JWT signed with the App private key →
  `POST /app/installations/{id}/access_tokens`). This is **additive**: produce the
  installation token and hand it to the SAME clone path (either via a provider-specific
  resolver branch, or by passing the minted token into `run_deploy`'s build deps). Do
  **not** store long-lived repo tokens (PRD §5.4 least-privilege). App private key +
  webhook secret are **host secrets read at runtime** (PRD §7, guardrail rule 6) — never
  committed.

---

## 4. HMAC specifics for the git hook (T-G4)

The reused `verify_signature` implements **Stripe's** scheme (`HMAC-SHA256` over
`f"{t}.{payload}"` with a timestamp-tolerance check). GitHub/GitLab differ slightly, so
T-G4 needs a thin per-provider adapter around the same primitive rather than calling
`verify_signature` verbatim:

- **GitHub** — header `X-Hub-Signature-256: sha256=<hex>` = `HMAC-SHA256(secret, raw_body)`
  with **no `t.` prefix and no timestamp**. Compute
  `hmac.new(secret, raw_body, sha256).hexdigest()` and `compare_digest` against the hex
  after the `sha256=` prefix. (Idempotency/replay handled separately via the delivery id +
  `_IdempotencyLRU`, since there's no signed timestamp.)
- **GitLab** — header `X-Gitlab-Token: <secret>` = the flat shared secret (no HMAC).
  Treat exactly like the notify `/hook` secret: hash the presented token and
  `compare_digest` against the stored hash (the `_webhook_candidate_digest` pattern).

Both legs: **verify before trusting any field**, reject non-`push` events with `200`
no-op (so the provider doesn't disable the hook), and `404`/`200`-no-op on an unknown
repo/branch (no connection match). Constant-time compares throughout.

---

## 5. The `WebSiteRecord` model & registry (`routes/web_registry.py`)

`WebSiteRecord` (dataclass) fields: `slug, user_id, repo, git_provider, ref, module_dir,
kind, created_at, expires_at, publish_dir, container_id, url`. `to_public()` omits
`user_id` (caller already knows it's theirs).

`WebRegistry` — FS-backed, layout `<root>/<user_id>/<slug>.json`
(`POCKETHANDS_WEB_REGISTRY_ROOT`, default `/.openhands/web-sites`):
- **Global uniqueness:** `slug_owner(slug)` scans every `<user>/<slug>.json`; the on-disk
  `user_id` is authoritative (not the dir name) — a tampered dir can't reassign ownership.
- **Owner-scoped reads/writes:** `get(user_id, slug)` / `delete(user_id, slug)` only touch
  the caller's segment and double-check the stored `user_id` (defence-in-depth) → a
  foreign/unknown slug reads as `None` → router 404. This is the §5 isolation backbone.
- **Admin enumeration:** `all_records()` for the background reaper (never reachable from a
  per-user route). `live_record(slug, now)` is the public, expiry-aware lookup behind
  `/web/tls-ask`.
- **Atomic-ish `put`:** write `.tmp` then `os.replace`.

### Reuse decision — `GitConnection` (T-G2)

Mirror `WebRegistry`/`WebSiteRecord` exactly:
- New dataclass `GitConnection` with the PRD §3.1 fields (`connection_id, user_id,
  provider, installation_id|gitlab_project_hook_id, repo_full_name, repo_id, branch,
  site_slug, webhook_secret (hashed), auto_deploy_enabled, created_at, last_event_at,
  last_deployed_commit, last_deploy_status`).
- New `GitConnectionRegistry` with the same FS layout
  (`<root>/<user_id>/<connection_id>.json`), owner-scoped `get`/`delete`/`list_for_user`,
  and a global lookup for the inbound path: **resolve `(provider, repo_id, branch)` →
  connection** (the webhook has no JWT, so this is the admin-scoped scan analogous to
  `slug_owner`/`live_record`). Store `webhook_secret` **hashed only** (`hash_api_key`).
- **Isolation invariant (PRD §3.1/§5.2):** before deploying, assert the resolved
  connection's `site_slug` belongs to `connection.user_id` — cross-check against the
  `WebSiteRecord` owner. A mismatch → reject (the T-G4 forge test).
- Migration-safe: tolerate missing/extra keys on read (mirror `_record_from_dict`).

---

## 6. Open decisions deferred to their tasks (no question raised)

These are **noted, not blocking** — each has a clear default the owning task will pick:

1. **Connection store backend** — FS-JSON (mirroring `web_registry`) vs the SQLite store
   the `push` package uses (`make_engine`/SQLAlchemy). **Default: FS-JSON**, because the
   site registry it must join against (`WebSiteRecord`) is FS-JSON and the isolation
   model is identical; revisit only if a real join/index need appears (T-G2's call).
2. **Coalesce/debounce mechanism** (PRD §3.3 step 5) — reuse the existing per-user
   1-in-flight cap (`_deploy_registry.user_has_inflight`) as the floor; "cancel-in-flight,
   build latest" is a T-G7 enhancement on top.
3. **GitHub App existence** — T-G5/T-G11's live GitHub leg depends on the operator
   registering the App (T-G10). Per PRD §7 + guardrail rule 7: **mock the GitHub API in
   tests, ship GitLab fully, gate only T-G11's live GitHub leg** on the real App. Not a
   blocker for T-G2…T-G9.

---

## 7. Files referenced (for the next iteration's fast lookup)

- `openhands/server/billing/tier_webhook.py` — Stripe inbound webhook (verify→dispatch).
- `openhands/server/billing/stripe_webhook.py` — `verify_signature` (HMAC-SHA256,
  constant-time, timestamp tolerance) + `_IdempotencyLRU`. **Reuse the HMAC primitive.**
- `openhands/server/push/notify_routes.py` — inbound `/hook/{webhook_id}` (secret-hash,
  `hmac.compare_digest`, row-owner isolation, rate limit, 202). `_webhook_candidate_digest`.
- `openhands/server/push/models.py` — `hash_api_key`, `InboundWebhook`, `AgentApiKey`
  (secret-hashed-only SQLite pattern).
- `tests/push/test_inbound_webhooks_{isolation,secret_hygiene,fire,management}.py` — the
  webhook test template (fake auth, SQLite factory, recording dispatcher).
- `openhands/server/routes/web_deploy.py` — manual deploy route, `configure_web_deploy`
  token seam, `_run_deploy` build driver, `_default_build_deps._clone` (token clone),
  `_resolve_token`, `_persist_site_record`.
- `openhands/server/routes/web_build_flow.py` — `WebDeployJob`, `run_web_deploy_job`
  (pure clone→detect→build→publish stage machine).
- `openhands/server/routes/web_registry.py` — `WebSiteRecord`, `WebRegistry` (per-user
  FS store, owner-scoped, global uniqueness). **Mirror for `GitConnection`.**
- `openhands/app_server/app.py:486-487` — where `configure_web_deploy` is wired to the
  shared APK token resolver.
