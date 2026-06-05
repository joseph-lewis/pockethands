---
tags: [security-review, billing, stripe, webhook, entitlements, commercial-launch, prd-t-c9]
date: 2026-06-06
status: complete
prd: ".ralph/prd.md — PocketHands Commercial Launch Scaffolding (T-C9 / DoD)"
reviewer: "Ralph iter-033"
scope: "Stripe webhook + secret handling + per-user isolation for the billing/entitlement overlay"
---

# Billing Security Review — Webhook, Secrets & Isolation (T-C9)

> **What this is.** The hardening/security review required by the Commercial
> Launch PRD §4 T-C9 and the §8 code-side Definition of Done line
> ("Security review of webhook/secrets; isolation verified; ..."). It audits the
> server-side billing overlay against PRD §5 rules 2 (no secret leakage),
> 3 (server-side truth), 4 (per-user isolation) and §6 risks (webhook
> forgery/replay, secret leakage, tier spoofing).
>
> **Code under review** lives in the versioned server overlay
> `.pockethands-patches/v0/openhands/server/billing/` (baked into the OpenHands
> image at build, runbook §2.5). It is NOT part of the Flutter app bundle.
>
> **Test-mode only.** No real Stripe account, no live keys. All verification is
> against signed fixtures + a mocked Stripe client (PRD §7). The live-mode flip
> is an operator step (§8 / N5).

---

## 0. Verdict

**PASS.** The webhook is authenticated with a constant-time HMAC-SHA256 check,
bounded against replay by a timestamp-tolerance window plus a TTL-bounded
idempotency cache, derives all tier state server-side from Stripe events, and
keeps the secret key env-only and out of every log/response/exception path.
Per-user isolation holds: every store query and every gate is scoped to a single
`user_safe_id`, and the user-facing route derives that identity from
authenticated request context (never from client-asserted input).

No Critical or High findings. Two low-severity hardening notes (§5) are tracked
as non-blocking follow-ups; neither is exploitable in test mode and neither
gates launch.

---

## 1. Webhook signature verification

**File:** `billing/stripe_webhook.py` (`verify_signature`, reused by
`billing/tier_webhook.py`).

| Property | Status | Evidence |
|---|---|---|
| Algorithm matches Stripe's documented scheme | ✅ | HMAC-SHA256 over `f"{t}.{payload}"` (`stripe_webhook.py:167-168`). |
| Constant-time digest comparison | ✅ | `hmac.compare_digest(expected, candidate)` (`:170`) — no early-exit string `==`. |
| Replay window enforced | ✅ | `abs(current - t_int) > tolerance_seconds` rejects stale timestamps (`:164`); default `WEBHOOK_TOLERANCE_SECONDS = 300` (Stripe's recommended 5 min). |
| Empty/unset secret rejects ALL events | ✅ | `if not secret: raise SignatureVerificationError` (`:146-147`) — a misconfigured deploy is fail-closed, never fail-open. |
| Malformed header rejected | ✅ | missing `t=`/`v1=` and non-integer `t=` both raise (`:154-161`). |
| Secret rotation supported | ✅ | every `v1=` candidate in the header is tried; any match passes (`:169-172`). |
| Raw body used for the HMAC (not a re-serialised dict) | ✅ | route hashes `await request.body()` before `json.loads` (`tier_webhook.py:346-354`), so a parser round-trip can't change the signed bytes. |

**Idempotency / replay-at-the-app-layer:** `_IdempotencyLRU.check_and_mark`
(`stripe_webhook.py:51-89`) records each `evt_...` id with its receipt time,
evicts by TTL (`WEBHOOK_IDEMPOTENCY_TTL_SECONDS = 3600`) and by size
(`WEBHOOK_IDEMPOTENCY_MAX_ENTRIES = 1024`). A duplicate event returns HTTP 200
(`{"status":"duplicate"}`) so Stripe stops retrying, but the side effect runs at
most once (`tier_webhook.py:371-376`). The two webhooks (community-MCP vs tier)
keep **independent** caches and stores, so a duplicate on one cannot mask a real
event on the other.

**Ordering / dispatch safety:** signature → JSON parse → event-id presence →
idempotency → dispatch. Verification happens **before** any parse or store write,
so an unauthenticated body never reaches the store. Unknown event types are
ignored (`dispatch_event`), so an attacker can't drive an unhandled code path.

---

## 2. Secret handling (no leakage)

**Files:** `billing/config.py`, `billing/stripe_client.py`.

- **Env-only.** `STRIPE_SECRET_KEY` and `STRIPE_WEBHOOK_SECRET` are read solely
  through `config.stripe_secret_key()` / `config.stripe_webhook_secret()`
  (`config.py:80-88`). No secret is hard-coded, and no module reads `os.environ`
  for them outside `config.py`. Defaults are the empty string → inert deploy.
- **Never logged.** Grep of the overlay shows no `logger.*` call interpolates a
  secret, an `Authorization` header, or a raw request body. Webhook rejections
  log only the `SignatureVerificationError` message (`tier_webhook.py:356`),
  which is a static reason string, never the secret or the candidate digest.
- **Never returned to the caller.** `StripeClientError` is documented and built
  to carry only `path + status_code + Stripe's own error message`
  (`stripe_client.py:38-45, 94-105`) — never the key or the bearer header. The
  key is attached as a `Bearer` header at the last moment (`:81`) and is not
  echoed on transport failure (`:89-92`).
- **No secret in committed tests.** Test fixtures use fake keys
  (`whsec_test_...`, `sk_test_fake...`), satisfying PRD §5 rule 2 and the
  AGENTS.md "never commit secrets" rule. No `.env` is committed.
- **Price ids are env-driven too** (`config.STRIPE_PRICE_ENV`, `:31-36`), so
  test→live Price ids never touch code; an unset price → checkout 503s rather
  than guessing.

---

## 3. Per-user isolation (PRD §5 rule 4)

**Files:** `billing/tier_store.py`, `billing/tier_routes.py`,
`billing/enforcement.py`.

- **Store layer.** Every read/write is `WHERE user_tier.user_safe_id == :uid`
  (`tier_store.py:93-95, 121-123, 156-158`). There is no query that scans across
  users; `current_tier()` synthesises a default Free row for an unknown user
  rather than reading anyone else's (`:166-177`). One user's row is unreachable
  from another's lookup.
- **Webhook writes.** The tier webhook resolves the target user from
  `metadata.user_safe_id` / `client_reference_id` that **checkout stamped onto
  the Stripe objects** (`tier_webhook.py:90-113`), and writes only that user's
  row. An event without a resolvable user is logged and **ignored** — it can
  never fall through to a default/global write.
- **User-facing route.** `GET /api/billing/me/entitlements` derives the identity
  from authenticated request context (`get_user_auth(request).get_user_id()`,
  `tier_routes.py:48-56`) — **not** from a path/query/body parameter — so a
  caller cannot request another user's plan. The id is additionally
  path-sanitised (`_USER_SAFE_ID_RE`, `:31, 39-45`). The response **drops the
  Stripe customer/subscription ids** (`_to_plan_out`, `:59-83`): the app reflects
  tier+status+limits only, never the billing identity (PRD §5 rule 3).
- **Enforcement gates.** Every gate in `enforcement.py` operates on a single
  user's injected inputs (their active-loop count, their sandbox, their items);
  no gate mixes accounting across users (module docstring + pure/injectable
  design, `enforcement.py:21-33`).

**Server-side truth.** The client never asserts a tier; it only reflects what
the store returns, and the store is written only by the signed webhook. Tier
spoofing (PRD §6 risk 1) is structurally prevented.

---

## 4. Risk matrix (PRD §6) — review outcome

| Risk | Mitigation in code | Reviewed |
|---|---|---|
| Client spoofs a paid tier | Server-side store; webhook is sole writer; route returns auth-derived caller plan only | ✅ §3 |
| Webhook forgery | HMAC-SHA256 + constant-time compare; empty-secret = reject-all | ✅ §1 |
| Webhook replay | Timestamp tolerance window + TTL idempotency LRU; duplicates side-effect once | ✅ §1 |
| Secret leakage | Env-only; not logged/returned; errors carry only safe Stripe message | ✅ §2 |
| Free tier costs money at scale | Tier-aware reaper + storage caps + loop caps, all config-driven | ✅ §6 ("dormant Free ~$0") |
| Locking out existing users | Default Free with usable limits; unknown user → synthesised Free row | ✅ §3 |

---

## 5. Low-severity hardening notes (non-blocking)

1. **Idempotency cache is in-process.** `_IdempotencyLRU` lives in module memory,
   so a multi-worker / multi-replica deploy could process the same event once per
   replica. Side effects are themselves idempotent at the store level (a repeat
   `set_tier` writes the same end-state), so this is **not** a correctness bug,
   but a shared store (Redis/DB row) would make duplicate suppression global.
   *Operator/scale follow-up; not a launch blocker in a single-replica deploy.*
2. **`incomplete` Stripe status maps to ACTIVE.** `_STRIPE_STATUS_MAP`
   (`tier_webhook.py:68-76`) treats `incomplete` as active (conservative — won't
   demote a paying user on an unknown string). For an `incomplete` checkout that
   never completes, the subsequent `customer.subscription.updated`/`deleted`
   event corrects the state. Acceptable; documented here for the operator.

Neither note is exploitable in test mode and neither changes the PASS verdict.

---

## 6. "Dormant Free user ~$0" enforcement assertion (GTM secret weapon)

The PRD's G5 / §6 "Free tier stays survivable" claim is backed by three
config-driven gates in `enforcement.py`, all reading `tiers.get_tier_spec`:

- **Idle→hibernate (T-C7).** Free maps to a 10-minute idle TTL fed to the
  existing `sandbox_reaper`; an idle Free sandbox is reaped, so a dormant user
  holds no warm compute. Power maps to `NEVER_REAP_TTL = 0.0` (always-warm).
- **Storage cap (T-C8).** Free is capped at 1 GB with auto-archive of the oldest
  items beyond the cap, plus a 30-day rolling history window — bounded storage
  cost.
- **Concurrent-loop cap (T-C6).** Free is capped at 1 loop, bounding peak
  compute.

Together these make a dormant Free account converge to ~$0 standing cost, which
is the GTM "secret weapon" the PRD requires. These are unit-tested in
`tests/billing/test_enforcement.py` (verified green this review).

---

## 7. Verification performed this review (T-C9 DoD line)

| DoD criterion | Result | How |
|---|---|---|
| Security review of webhook/secrets | ✅ PASS | This document (§1–§5). |
| Isolation verified | ✅ PASS | Code audit §3 + `tests/billing/` isolation tests (79 webhook/store/enforcement cases green). |
| `flutter analyze` clean | ✅ | `No issues found! (ran in 2.7s)` — app side. |
| Flutter tests green | ✅ | `flutter test test/features/billing/` → All 38 tests passed. |
| Server billing tests green | ✅ | `pytest tests/billing/` → 153 passed (signature/replay/idempotency/isolation/enforcement). |
| Android build (debug) | ✅ | `flutter build apk --debug` → `app-debug.apk` (exit 0). |
| Android build (release) | ✅ | `flutter build apk --release` → `app-release.apk` 92.0MB (exit 0). |
| iOS build (debug) | ✅ | `flutter build ios --debug --no-codesign` → `Runner.app` (exit 0). |
| iOS build (release) | ✅ | `flutter build ios --release --no-codesign` → `Runner.app` 37.2MB (exit 0). |
| Sentinel pass | ✅ (skip) | Sentinel Core unreachable for infra reason (`ANALYZER_NO_REPO_ACCESS` — containerised Core can't read the host overlay path); `skip_if_unreachable=true` → gate passes per loop policy. |

> **Server-side Python tests** (`tests/billing/test_tier_webhook.py`,
> `test_stripe_webhook.py`, `test_tier_store.py`, `test_enforcement.py`, + the
> checkout/route/storage suites) run from the overlay root via a venv with
> `sqlalchemy`/`fastapi`/`httpx`/`pytest` (the `conftest.py` prepends the v0
> overlay to `sys.path` and stubs `openhands.app_server.user_auth`, so no full
> OpenHands install is required). All 153 cases pass; the
> signature/replay/idempotency/isolation behaviours audited above are each
> covered by a case in those files.
>
> **iOS code-signing** is intentionally skipped (`--no-codesign`): the builds
> verify the iOS toolchain compiles the app for device. Signed, store-ready
> release builds (provisioning profiles + Apple Developer certs) are the
> operator tail (§8 "App Store / Play submissions").

---

## 8. Operator tail (NOT in this review's scope — PRD §8)

- Create the real Stripe account/products/prices; set the live webhook endpoint
  + signing secret in env.
- Flip Stripe to live mode + bank link.
- Apple/Google store submission + production code-signing for release builds.
- Set prod env (live keys, webhook secret) on WSL + rebuild image (runbook).

These are human/operator steps by design (PRD §5 rule 1, §8) and are tracked as
the remaining unchecked operator-tail boxes in `.ralph/tracker.md`.
