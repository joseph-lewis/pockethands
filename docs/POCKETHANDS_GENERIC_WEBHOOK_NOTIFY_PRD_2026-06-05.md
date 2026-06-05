---
tags: [project-doc, pockethands, notify, webhooks, integration]
date: 2026-06-05
status: planned
---

# PocketHands — Generic Inbound Webhook Notify (Lovable / Base44 / any builder)

## 0. TL;DR / Problem statement

Today PocketHands' phone-notify path (`/api/v1/notify/send`) is driven by a
local CLI (`gocode-notify`) that installs stop-hooks into **locally-installed**
coding tools (Claude Code, Cursor, OpenCode). Cloud "vibe-coded" app builders —
**Lovable, Base44, Bolt.new, v0, Replit Agent**, etc. — have **no local config
dir and no local CLI process**, so there is nothing for the CLI to detect or
hook. They DO, however, almost universally support **outbound webhooks** (fire
an HTTP POST when a build/deploy/run finishes).

This PRD adds a **generic, tool-agnostic inbound webhook receiver** so ANY such
builder (or any service that can POST JSON) can trigger a phone notification.
The design is deliberately NOT per-builder: we do not hardcode Lovable/Base44
names into auth or routing. Instead a user creates **one or more** inbound
webhooks (each with its own URL + secret + friendly label), pastes that URL
into the builder's webhook settings, and the builder's "build finished" event
fans out to the user's phone via the EXISTING `PushDispatcher`.

**Explicit requirement (user-stated): a user MUST be able to add MULTIPLE
webhooks** — e.g. one for Lovable, one for Base44, one for Bolt — each
independently revocable, each with its own secret, all isolated to that user.

### What this PRD does NOT do (scope guardrails)

- It does **NOT** attempt to sync rules / skills / MCP tools from Lovable/Base44.
  Those builders do not expose agent configs as files in a recognizable
  `.cursor/` / `.claude/` structure; there is nothing for the existing
  `agent_config_import` pipeline to read. Config-sync for cloud builders is
  explicitly out of scope and is NOT achievable with the current model. This
  PRD is **notify-only**.
- It does **NOT** add per-builder integrations, OAuth, or builder API polling.
  We are a passive receiver of inbound webhooks, nothing more.
- It does **NOT** touch the `gocode-notify` CLI or the local stop-hook path.

## 1. Background — how notify works today (do not regress this)

Read these files before writing any code:

- `.pockethands-patches/v0/openhands/server/push/notify_routes.py` — the
  `/api/v1/notify` router: `/pair/start`, `/pair/claim`, `/notify/send`,
  `/notify/keys`. Auth model: `/notify/send` is authed by a scoped `gck_…`
  Bearer key resolved to its bound `user_id` (NEVER body-supplied).
- `.pockethands-patches/v0/openhands/server/push/models.py` — the SQLite
  models (`DeviceToken`, `PairingCode`, `AgentApiKey`, `NotifySettings`,
  `NotifyProjectSettings`, …). New tables are added to `init_db()`'s explicit
  table list (there is NO alembic in this overlay — `create_all` only).
- `.pockethands-patches/v0/openhands/server/push/dispatcher.py` — the
  `PushDispatcher.send_for_event(...)` fan-out (topic push + per-device-token
  push via FCM) and `_SOURCE_LABEL` (tray label per source) + the cross-source
  dedupe window.

### Hard invariants inherited from the existing system (§0.4 isolation)

1. **Per-user isolation is non-negotiable.** Every notification resolves its
   `user_id` from the authenticating secret (the webhook's bound user), NEVER
   from request-body data. A webhook secret minted for user A can NEVER cause a
   push to user B's devices.
2. **Secrets are stored hashed only.** Like `AgentApiKey.key_hash`, the webhook
   signing secret is persisted as a SHA-256 hash; the plaintext is shown to the
   user exactly once at creation and never again.
3. **`extra="forbid"` on every request schema.** Block smuggled `user_id` or
   any unexpected field (returns 422).
4. **Reuse `PushDispatcher`** — do not build a second fan-out path.

## 2. Data model — multiple webhooks per user (the core requirement)

Add ONE new table, `InboundWebhook`, to `models.py`. It is the direct sibling
of `AgentApiKey` (which already proves "N secrets per user" works), but for
**inbound** triggers rather than the CLI's outbound `gck_` keys.

```python
class InboundWebhook(Base):
    """A user-created inbound webhook endpoint that triggers a phone push.

    One row per webhook; a user may hold MANY (one per cloud builder — Lovable,
    Base44, Bolt, …). Each has its own opaque `webhook_id` (URL path segment)
    and its own signing `secret_hash`. Per-user isolation (§0.4): the push fans
    out ONLY to the bound `user_id`'s devices; the inbound request never carries
    a user id. Like AgentApiKey we persist ONLY the SHA-256 hash of the secret;
    the plaintext is returned once at creation and never stored.
    """

    __tablename__ = "inbound_webhooks"

    # `webhook_id` is the public, unguessable URL segment (uuid4 hex, 32 chars).
    # It is NOT a secret on its own — the `secret` (HMAC) is what authenticates.
    webhook_id = Column(String(32), primary_key=True)
    user_id = Column(String(255), nullable=False, index=True)
    label = Column(String(255), nullable=False, default="")   # "Lovable", "Base44 prod", …
    secret_hash = Column(String(64), nullable=False)           # SHA-256(plaintext secret)
    # Optional default source label so the tray entry reads "Lovable" etc. Free
    # text, max 32 chars, sanitized. Distinct from the strict NotifySource enum
    # used by the CLI path — inbound builders are open-ended, so this is a label
    # not an enum (see §4 for how the dispatcher consumes it).
    source_label = Column(String(32), nullable=False, default="webhook")
    created_at = Column(DateTime(timezone=True), nullable=False,
                        default=lambda: datetime.now(timezone.utc))
    last_fired_at = Column(DateTime(timezone=True), nullable=True)
    fire_count = Column(Integer, nullable=False, default=0)
    revoked_at = Column(DateTime(timezone=True), nullable=True)

    __table_args__ = (
        Index("ix_inbound_webhooks_user_id", "user_id"),
    )
```

- Add `InboundWebhook.__table__` to the `init_db()` table list and to
  `__all__` in `models.py`.
- **No alembic** — `create_all` only (matches the overlay convention). Adding a
  table is safe; do NOT add columns to existing tables in a way that requires
  migration.

### Why a hashed secret AND an unguessable id?

- `webhook_id` (in the URL) lets us look up the row in O(1) without exposing
  the secret in the URL (URLs leak into logs/proxies).
- `secret` (HMAC signing key) authenticates the POST body so a leaked URL alone
  cannot fire a push. Builders that support webhook signing send an HMAC header;
  builders that don't can pass the secret as a Bearer token (§3.2 fallback).

## 3. API surface

All new endpoints live under the existing `notify_router`
(`prefix="/api/v1/notify"`). Management endpoints are JWT-authed (the app);
the inbound trigger is secret-authed (the builder).

### 3.1 Management — JWT-authed (the Flutter app's "Webhooks" screen)

| Method | Path | Purpose |
|---|---|---|
| `POST` | `/notify/webhooks` | Create a webhook. Body `{label, source_label?}`. Returns `{webhook_id, url, secret}` — **`secret` returned ONCE**. |
| `GET` | `/notify/webhooks` | List the caller's webhooks (no secrets). |
| `DELETE` | `/notify/webhooks/{webhook_id}` | Revoke (soft-delete: set `revoked_at`). 404 if not the caller's. |
| `POST` | `/notify/webhooks/{webhook_id}/rotate` | Rotate the secret (new `secret` returned once). |

- `url` is the fully-qualified inbound URL:
  `https://oh.jeltechsolutions.com/api/v1/notify/hook/{webhook_id}`.
- **Multiple webhooks**: `POST /notify/webhooks` simply inserts another row.
  Enforce a sane cap — **max 25 active (non-revoked) webhooks per user** — to
  prevent abuse (mirror `MAX_ACTIVE_CODES_PER_USER`). Over-cap → 409 with a
  clear message.
- List/Delete/Rotate ALWAYS filter by the JWT-resolved `user_id`. Cross-user
  access → 404 (never 403 — don't leak existence).

### 3.2 Inbound trigger — secret-authed (the builder POSTs here)

```
POST /api/v1/notify/hook/{webhook_id}
```

Authentication — accept any of these, server computes `SHA-256(provided)` and
constant-time-compares to the row's `secret_hash`:

1. `Authorization: Bearer <secret>` (canonical — works for every builder).
2. `X-PocketHands-Secret: <secret>` (header fallback for builders that reserve
   the `Authorization` header).
3. `X-PocketHands-Signature: sha256=<hex>` where `<hex> = SHA-256(secret)` — an
   HMAC-style header for builders that only emit a signature header. (Per D1 we
   compare hashes, not a true HMAC over the body, because we never store the
   plaintext secret needed to key a real HMAC.)

Body schema (`extra="forbid"`, every field optional):

```jsonc
{
  "kind": "finished",              // finished|error|awaiting_input; default finished
  "title": "Lovable build done",   // optional; server default per-kind if omitted
  "body": "Your app deployed.",    // optional; server default per-kind if omitted
  "project": "my-cool-app",        // optional free-text shown in the tray
  "url": "https://lovable.dev/..." // optional deep-link the notification opens
}
```

- `user_id` resolves from the webhook row, NEVER the body.
- `source` is taken from the row's `source_label`, NOT the body (no spoofing).
- Reuse `_DEFAULT_TITLES` / `_DEFAULT_BODIES`; unknown `kind` → `finished` copy.
- Success: bump `last_fired_at` + `fire_count`, call
  `dispatcher.send_for_event(...)`, return `202 {"status":"sent","devices":N}`.
- Revoked webhook → `401`. Unknown `webhook_id` → `404`.
- **Rate limit**: max 60 fires per webhook per 60s (reuse the `/pair/claim`
  rate-limit helper pattern). Over-limit → `429`.

## 4. Dispatcher integration

`PushDispatcher.send_for_event(...)` already does the topic + per-device fan-out
and applies a tray label from `_SOURCE_LABEL`. Inbound webhooks pass an
open-ended `source_label` (free text) rather than the strict `NotifySource`
enum the CLI uses. Two small changes:

1. In `dispatcher.py`, when the incoming `source` is not a known key in
   `_SOURCE_LABEL`, fall back to a **sanitized, title-cased** version of the
   provided `source_label` (cap 32 chars, strip control chars) rather than a
   hardcoded default. Known sources keep their exact existing labels (no
   regression). Add `"webhook": "Webhook"` as the default label.
2. The inbound route maps the webhook fire onto the SAME `send_for_event`
   contract the CLI uses (`kind`, `source`, `project`, `title`, `body`, deep-
   link `url`). Do NOT add a parallel fan-out method.

Cross-source dedupe: leave the existing 30s dedupe window in place. Inbound
webhooks generally won't collide with CLI sends, but if a user wires the same
event twice the existing dedupe protects them for free.

## 5. Flutter app — "Webhooks" management screen

Add a screen under the existing Notify/Connected-agents settings area
(mirror `pockethands/lib/features/settings/.../connected agents` patterns —
locate the existing `/notify/keys` management screen and sit beside it).

Requirements:

- **List** all the user's webhooks (`GET /notify/webhooks`): label, source
  label, masked status, `last_fired_at` ("last fired 3m ago" / "never"),
  `fire_count`, and a copy-URL button.
- **Add webhook** (FAB / "+"): a sheet asking for a **label** (required, e.g.
  "Lovable") and an optional **source label** (defaults to the label). On
  create, show the returned **URL + secret** with copy buttons and a clear
  "you won't see this secret again — paste it into your builder now" warning.
  Then return to the list, which now shows the new row. The user can repeat
  this to add **as many webhooks as they need** (Lovable + Base44 + Bolt …).
- **Per-row actions**: Copy URL, Rotate secret (re-shows secret once), Revoke
  (confirm dialog → `DELETE`).
- **Empty state**: a short explainer ("Get a phone notification when a cloud
  app builder finishes a build. Create a webhook, paste its URL into Lovable /
  Base44 / Bolt / any service that supports webhooks.") + the Add button.
- **Help affordance**: a small "How do I wire this up?" link → a static doc /
  bottom-sheet with the generic recipe (paste URL, paste secret as Bearer/
  X-PocketHands-Secret, pick the "build finished" event). Keep it builder-
  agnostic; optionally list 1-line hints for Lovable/Base44/Bolt/v0/Replit but
  do NOT hardcode any builder-specific logic in code.

Networking: add the 4 management calls to the existing notify service Dio
client (mirror the `/notify/keys` methods). No new auth — reuse the JWT
interceptor already in place.

## 6. Decisions (resolve before coding)

- **D1 — HMAC vs hashed-secret compare.** We persist only `SHA-256(secret)`, so
  we cannot key a true HMAC over the request body (that needs the plaintext).
  **Decision:** authenticate by comparing `SHA-256(provided_secret)` to the
  stored `secret_hash` using a constant-time compare. Accept the secret via
  `Authorization: Bearer`, `X-PocketHands-Secret`, or an
  `X-PocketHands-Signature: sha256=<SHA-256(secret)>` header. This is simpler,
  works for every builder, and keeps "plaintext never stored." (A real
  body-HMAC would require storing the plaintext or a reversibly-encrypted
  secret — rejected for the same reason `AgentApiKey` stores only a hash.)
- **D2 — source is a label, not an enum, for inbound.** The strict
  `NotifySource` enum stays for the CLI path. Inbound builders are open-ended,
  so `source_label` is sanitized free text. Do not force builders into the
  enum.
- **D3 — soft-delete (revoke), not hard-delete.** Revoking sets `revoked_at`
  so a leaked URL stops working immediately while preserving `fire_count`
  history. (Optionally GC revoked rows older than 90 days — nice-to-have, not
  required.)
- **D4 — cap at 25 active webhooks/user.** Enough for every builder a user
  could plausibly use; prevents row-spam abuse.

## 7. Test plan (server)

Add a test module beside the existing notify tests. Cover:

1. **Multiplicity**: create 3 webhooks for one user → all 3 listed, each with a
   distinct `webhook_id` + URL; firing each pushes independently.
2. **Isolation (§0.4)**: user A's webhook secret can NEVER push to user B; B
   cannot list/delete/rotate A's webhook (404).
3. **Auth**: correct secret → 202; wrong secret → 401; revoked → 401; unknown
   id → 404; missing secret → 401.
4. **Secret hygiene**: plaintext returned exactly once on create + rotate;
   never present in `GET /notify/webhooks`; only the hash is in the DB.
5. **`extra="forbid"`**: a smuggled `user_id` (or any unknown field) in the
   inbound body or create body → 422.
6. **Defaults**: omitted `title`/`body` fall back to per-kind copy; unknown
   `kind` → finished copy; `source` comes from the row, not the body.
7. **Cap**: 26th create → 409.
8. **Rate limit**: 61 fires in 60s → 429.
9. **Dispatcher**: fire calls `send_for_event` once with the row's
   `source_label`; unknown source label is sanitized + title-cased; known
   sources unchanged (no regression).

## 8. Acceptance criteria

- [ ] A user can create **multiple** webhooks (≥2 simultaneously), each with its
      own URL + secret + label, and revoke any one without affecting the others.
- [ ] Pasting a webhook URL+secret into a real outbound-webhook config (or a
      `curl` POST) delivers a phone push within the existing notify latency.
- [ ] Per-user isolation holds (test #2 green).
- [ ] Plaintext secret is shown once and never stored (test #4 green).
- [ ] No regression to the existing CLI `/notify/send` path or `gocode-notify`.
- [ ] `agent_config_import` is untouched (this PRD is notify-only).

## 9. Out of scope / future

- Config sync (rules/skills/MCP) from cloud builders — blocked by their lack of
  file-based agent configs; revisit only if a builder ships a documented config
  export.
- Per-builder verified signature schemes (true HMAC over body) — only if a
  high-value builder requires it; would need an encrypted-secret column.
- A registry-refactor of the `agent_config_import` loaders — tracked separately
  (the research surfaced it as a worthwhile cleanup but it's not part of this
  notify-only scope).

## 10. Key files

- `.pockethands-patches/v0/openhands/server/push/models.py` — new `InboundWebhook`.
- `.pockethands-patches/v0/openhands/server/push/notify_routes.py` — new routes.
- `.pockethands-patches/v0/openhands/server/push/dispatcher.py` — label fallback.
- `pockethands/lib/features/settings/.../` — new Webhooks screen + service calls.
- Deploy: rebuild the Docker image per runbook §2.5 (overlay bake), then the new
  tables auto-create via `init_db()` on startup (no migration).
