# `openhands.server.billing`

Entitlements + Stripe webhook subsystem (PRD §9).

## Files

- `models.py` — single SQLAlchemy table `user_entitlements`
- `storage.py` — engine cache, CRUD, `has_entitlement(user, name)` gate
- `config.py` — env-var accessors (`STRIPE_WEBHOOK_SECRET`,
  `STRIPE_SECRET_KEY`, `OH_BILLING_DB_PATH`, …)
- `stripe_webhook.py` — `POST /api/v1/billing/stripe-webhook`, stdlib
  HMAC-SHA256 signature verification, idempotency LRU, dispatch
- `routes_user.py` — `GET /api/users/me/entitlements`
- `routes_admin.py` — `POST /api/v1/admin/entitlements/{user_safe_id}` grant/revoke
- `schemas.py` — Pydantic request/response shapes

## Wire contract

```
POST /api/v1/billing/stripe-webhook
  headers: Stripe-Signature: t=<unix>,v1=<hmac_sha256(t.body)>
  body:    raw Stripe Event JSON
  → 200 {status:"ok"|"duplicate", event_id}
  → 400 invalid signature / body / missing event id

GET  /api/users/me/entitlements
  → 200 {entitlements: [EntitlementOut, ...]}

POST /api/v1/admin/entitlements/{user_safe_id}
  body: {entitlement, action: grant|revoke, expires_at?, reason}
  → 200 EntitlementOut
  → 401 unauth / 403 not admin / 404 nothing to revoke
```

## Signature verification

Implemented in `stripe_webhook.verify_signature` using stdlib `hmac` + `hashlib`.
No dependency on the `stripe` Python package — the verification scheme is
documented and stable. Production gets `STRIPE_WEBHOOK_SECRET` from env;
empty/unset secret means **every** event is rejected (defence in depth).

## Idempotency

`stripe_webhook._idempotency` is a process-local LRU keyed by event id
(`evt_...`) with 1-hour TTL and 1024 entries (configurable via
`config.WEBHOOK_IDEMPOTENCY_*`). Multi-process deploys should add a
shared Redis layer in a future iteration — for v1 single-process is fine.

## Community-submit gate

`openhands.server.mcp_community.config.can_submit` now consults
`storage.has_entitlement(user_safe_id, 'community_submit')` first, then
falls back to `OH_MCP_COMMUNITY_SUBMITTERS_FALLBACK` (founders / early
testers), then to the original `OH_MCP_COMMUNITY_SUBMITTERS` env var.
The fallback precedence is documented in `mcp_community/README.md`.
