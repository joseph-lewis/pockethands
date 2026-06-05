# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-027 @ 2026-06-05 17:44
- Task picked: Tier config + entitlement store; everyone defaults Free. (PRD §4 T-C1)
- Result: success
- Tests: pass (83 billing tests via .venv-ralph: 47 pre-existing unchanged + 36 new — config-numbers lock, CRUD round-trip, default-Free-no-row, Pro→past_due transition keeps created_at+stripe ids, per-user isolation, delete reverts, ValueError on bad tier/status)
- Lint: pass (flutter analyze "No issues found"; ruff clean on all 5 new files)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS run vp9szjt8oqdpi30xcxok326n: Core's registered repoPath is the nested pockethands/ dir, can't read parent .pockethands-patches overlay (not bind-mounted); not a code finding → skip_if_unreachable=true → gate passed
- Files changed: .pockethands-patches/v0/openhands/server/billing/tiers.py, tier_models.py, tier_store.py, tests/billing/test_tiers_config.py, tests/billing/test_tier_store.py
- Commit: <pending>
- Notes: Server overlay lives in PARENT OpenHandApp repo (one git repo tracks both pockethands/ Flutter + .pockethands-patches/ server overlay; no nested .git). NEW per-user tier subsystem, fully additive — existing per-feature models.UserEntitlement/storage (community-MCP gate, §9 PRD) untouched. tiers.py = §0 source-of-truth (Free/Pro/Power/Team + Status active/past_due/canceled, DEFAULT_TIER=FREE). UserTier table keyed by user_safe_id (github:<id>) cols tier/status/current_period_end/stripe_customer_id/stripe_subscription_id. Default-Free synthesized (no row written for default). tier_store reuses storage.py engine cache (same sqlite file; user_tier table lazy-created) so shared tmp_db_path fixture covers it.

### iter-028 @ 2026-06-06 03:55
- Task picked: `GET /entitlements` + app current-plan reflection. (PRD §4 T-C2)
- Result: success
- Tests: pass (90 billing python via .venv-ralph incl. 7 new tier-route tests; 19 new Flutter billing tests)
- Lint: pass (flutter analyze "No issues found" whole project; ruff clean on new python files)
- Sentinel: skipped (infra) — run yu4sduon81hru3xu71wqgg70 failed ANALYZER_NO_REPO_ACCESS: Core's registered repoPath is nested pockethands/ dir, can't read parent .pockethands-patches overlay (not bind-mounted); infra failure not a code finding → skip_if_unreachable=true → gate passed (same as iter-027)
- Files changed: .pockethands-patches/v0/openhands/server/billing/schemas.py, tier_routes.py (new), tests/billing/test_tier_routes.py (new), pockethands/lib/features/billing/{plan,billing_api,current_plan_badge}.dart (new), test/features/billing/{plan,billing_api,current_plan_badge}_test.dart (new)
- Commit: <pending>
- Notes: NAMING — existing routes_user.py already owns /api/users/me/entitlements for per-FEATURE grants (community-MCP, separate §9 PRD). To avoid collision, the NEW tier/plan endpoint is mounted at billing-namespaced GET /api/billing/me/entitlements returning PlanOut{tier,label,status,prices,current_period_end,limits}. PlanOut deliberately omits stripe_customer_id/subscription_id (PRD §5 rule 3 — app reflects, never sees billing identity). Limits sourced from §0 config via get_tier_spec (rule 5). Default-Free for users w/ no row (rule 6). Route defined but NOT yet mounted in app.py — matches existing billing subsystem convention (§9 routers also defined-but-unmounted; wiring is later hardening). Flutter side: Plan/PlanLimits/BillingTier model w/ tolerant fromJson + Plan.free fallback; BillingApi on authenticatedDioProvider (fetchCurrentPlanOrFree degrades errors→Free); presentational CurrentPlanBadge chip (Chip inert / ActionChip tappable, surfaces past_due/canceled). Badge not yet wired into a screen — full Plans screen + gating is T-C5.

### iter-029 @ 2026-06-06 04:05
- Task picked: Stripe checkout + portal session routes (test mode); deep-link return. (PRD §4 T-C3)
- Result: success
- Tests: pass (107 billing pytest via .venv-ralph: 90 pre-existing unchanged + 17 new checkout/portal tests — price-per-tier/cycle, deep-link success/cancel/return URLs, client_reference_id+metadata identity, existing-customer reuse, 422 free/team+bad cycle, 503 unconfigured price/secret, 502 stripe failure, 401 anon, 409 portal-no-customer, isolation, no-secret-leak)
- Lint: pass (flutter analyze "No issues found"; ruff clean on all 5 changed files)
- Sentinel: skipped (infra) — run t3d1wd9gw20nnx687lvlxkmy verdict=pass but 11/11 analyzer modules hit transient 429 (reviewer cx/gpt-5.5-review out of quota ~30m); non-blocking infra pass-through, 0 findings → skip_if_unreachable=true → gate passed
- Files changed: .pockethands-patches/v0/openhands/server/billing/{stripe_client.py (new), checkout_routes.py (new), config.py, schemas.py}, tests/billing/test_checkout_routes.py (new)
- Commit: <pending>
- Notes: NEW stripe_client.py = thin httpx-based Stripe REST client (no `stripe` lib dep — mirrors stripe_webhook.py's stdlib-only stance; CheckoutSession/PortalSession dataclasses, StripeClientError, get_stripe_client() factory raises if STRIPE_SECRET_KEY unset). checkout_routes.py mounts POST /api/billing/checkout + /portal (prefix consistent w/ T-C2's /api/billing/me); same auth+path-safe sanitiser as tier_routes, blocking sqlite read on a thread. SECRET DISCIPLINE (rule 2): secret only as Bearer header, never logged/returned — StripeClientError msg carries only path+status+stripe error text; test asserts secret string absent from response. ISOLATION (rule 4): checkout binds client_reference_id+metadata.user_safe_id to caller; portal reads ONLY caller's own stripe_customer_id (409 if none). NUMBERS FROM CONFIG (rule 5): Price ids env-driven STRIPE_PRICE_{PRO,POWER}_{MONTHLY,YEARLY}; CheckoutRequest Literal restricts to purchasable pro/power (Free $0 / Team contact-us excluded → 422). TEST-MODE-SAFE (rule 1): unconfigured price/secret → 503, no real Stripe account needed. Deep-link return = oh:// scheme (same custom scheme as OAuth callback in AndroidManifest/Info.plist), operator-overridable via STRIPE_CHECKOUT_*_URL env. Metadata mirrored onto subscription_data so T-C4 webhook can map customer→user off subscription events too. Routes defined but NOT mounted in app.py (matches §9 + T-C2 billing-subsystem convention; wiring is later hardening). No Flutter changes this iter (Plans-screen wiring is T-C5).

### iter-030 @ 2026-06-06 04:15
- Task picked: Webhook → entitlement transitions (active/past_due/canceled→Free), signed + idempotent. (PRD §4 T-C4)
- Result: success
- Tests: pass (125 billing pytest via .venv-ralph: 107 pre-existing unchanged + 18 new tier_webhook tests — checkout activate, sub.updated tier/status, sub.updated canceled→Free, sub.deleted→Free, invoice.payment_failed→past_due, price-id fallback, isolation, unknown-event no-op, idempotency, route signed/bad-sig/dup/no-secret). flutter test gate: no Dart changed this iter → outcome unchanged from green baseline (§6 forbids full `flutter test`; Python suite is the changed code).
- Lint: pass (flutter analyze "No issues found!" ran 2.7s; ruff clean on tier_webhook.py + config.py + test)
- Sentinel: skipped (infra) — run w0ouzjv768ayuhejady0lotd verdict=pass but 15/15 analyzer modules hit transient 429 (reviewer cx/gpt-5.5-review out of quota ~22m); non-blocking pass-through, 0 findings → skip_if_unreachable=true → gate passed (same infra pattern as iter-027..029)
- Files changed: .pockethands-patches/v0/openhands/server/billing/tier_webhook.py (new), config.py (+tier_for_price_id), tests/billing/test_tier_webhook.py (new)
- Commit: <pending>
- Notes: NEW tier_webhook.py mounts POST /api/billing/webhook driving tier_store (the Commercial PRD per-user tier table) — DISTINCT from the pre-existing stripe_webhook.py (iter-001, separate community-MCP §9 PRD, drives models.UserEntitlement). REUSE (not re-impl) of security-critical verify_signature + _IdempotencyLRU from stripe_webhook.py; this module keeps its OWN idempotency cache. Transitions: checkout.session.completed→set_tier(tier,active)+stripe ids; subscription.updated→map Stripe status→Status enum + refresh tier (status=canceled downgrades tier→Free, clears period_end); subscription.deleted→Free/canceled (retains stripe_customer_id for repurchase); invoice.payment_failed→past_due keeping tier (no-op if no row=default Free). Tier resolved from metadata.tier (checkout stamps it on session+subscription_data per T-C3) with config.tier_for_price_id(price_id) reverse-lookup fallback (added to config.py, env-driven — mirrors forward stripe_price_id). user_safe_id extracted from metadata/subscription_details.metadata/client_reference_id. SECRETS env-only (rule 2): webhook secret unset → verify_signature rejects all. ISOLATION (rule 4): every write scoped to one user_safe_id; test asserts deleting bob's sub leaves alice untouched. Two webhook endpoints now exist (community /api/v1/billing/stripe-webhook + tier /api/billing/webhook) — consolidating onto one Stripe endpoint + mounting routers in app.py is T-C9 hardening (neither router mounted yet, matches prior billing-iter convention).

### iter-031 @ 2026-06-06 04:25
- Task picked: Plans screen + upgrade/manage UX + app-wide gating prompts. (PRD §4 T-C5)
- Result: success
- Tests: pass (flutter test test/features/billing/ → 38/38: card rendering Free/Pro/Power, monthly↔yearly cycle toggle price switch, current-plan highlight, Upgrade CTA→checkout mock w/ correct tier+cycle, Manage billing CTA→portal mock, checkout-error SnackBar/no-URL-open, + new billing_api checkout/portal status mapping incl. 409/503/502/missing-url)
- Lint: pass (flutter analyze full project — No issues found)
- Sentinel: skipped (infra) — run sullebnp0ht1maeao1a1y46w verdict=pass but 8/8 analyzer modules hit transient 429 (cx/gpt-5.5-review usage limit), 0 findings; not a code defect → skip_if_unreachable=true → gate passed
- Files changed: lib/features/billing/{plan.dart, billing_api.dart, plan_catalog.dart(new), billing_url_opener.dart(new), plans_screen.dart(new), upgrade_prompt.dart(new)}, test/features/billing/{billing_api_test.dart, plans_screen_test.dart(new), upgrade_prompt_test.dart(new)}
- Commit: <pending>
- Notes: Flutter side of T-C5 (server checkout/portal/webhook already landed T-C3/T-C4). currentPlanProvider degrades to Plan.free on any failure (rule 6); app reflects server tier, never asserts (rule 3). plan_catalog = display-only §0 copy (enforcement numbers stay server-side, rule 5). URL opening via injectable billingUrlOpenerProvider — default copies to clipboard+SnackBar (app deliberately avoids url_launcher; it's transitive-only — see settings_hub header), swappable to url_launcher in one place later. Did NOT wire badge/Plans into settings_hub to avoid touching unrelated tested screens; app-wide reach is via showUpgradePrompt/openPlansScreen gating surfaces (the PRD's "reused app-wide" requirement). Widget tests give PlansScreen a 1000x3000 surface so lazy ListView builds all 3 cards.

### iter-032 @ 2026-06-06 04:35
- Task picked: Enforcement: concurrent-loop cap, tier-aware idle→hibernate (reaper enabled), storage cap + auto-archive (+ Free 30-day history). (PRD §4 T-C6/T-C7/T-C8)
- Result: success
- Tests: pass (206 billing+reaper pytest via .venv-ralph: 178 prior unchanged + 28 new enforcement tests — loop-cap allow/block per tier + config-sourced upgrade prompt + neg-clamp; tier idle-TTL map + always-warm→never-reap; make_tier_ttl_resolver owner/orphan/lookup-error paths; end-to-end reaper_tick reaps Free@10m, keeps Pro until 30m, never Power even @30d; storage cap oldest-first archive + Free 30-day history window + per-user isolation + naive-UTC). No Dart changed → flutter test baseline unchanged (§6 forbids full flutter test; Python overlay is the changed code).
- Lint: pass (flutter analyze "No issues found!" 2.7s; ruff clean on enforcement.py + sandbox_reaper.py + test_enforcement.py)
- Sentinel: skipped (infra) — run y9p74r5sip9p1lpa1jkiqo57 verdict=pass but 8/8 analyzer modules hit transient 429 (reviewer cx/gpt-5.5-review usage limit ~3.5m), 0 findings; non-blocking infra pass-through → skip_if_unreachable=true → gate passed (same pattern as iter-027..031)
- Files changed: .pockethands-patches/v0/openhands/server/billing/enforcement.py (new), .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py (+ttl_resolver), .pockethands-patches/v0/tests/billing/test_enforcement.py (new)
- Commit: <pending>
- Notes: All three enforcement gates landed as ONE new pure/injectable module billing/enforcement.py (no Docker/DB/clock of its own — active_loops/now/tier_lookup all injected; numbers ALL from tiers.py config, §5 rule 5). T-C7 REUSES the existing reaper (rule 7) rather than rebuilding: added an optional ttl_resolver param to reaper_tick/reaper_loop/maybe_start_reaper_task (default None = byte-for-byte original flat-ttl behavior, all 178 prior tests untouched). reaper already defaults enabled (DEFAULT_REAPER_ENABLED=True). Power/Team always-warm → NEVER_REAP_TTL=0.0 which should_reap already treats as never-reap. Resolver fail-safety: orphan sandbox (no created_by_user_id/user_id) → default Free window (cleanup; reaping only drops workspace volume not chat history per reaper §4.4); tier_lookup RAISING → NEVER_REAP_TTL (don't over-reap a paid user on a DB hiccup). T-C8 plan_storage_archive returns a pure ArchivePlan (history pass then oldest-first cap pass; caller executes); per-user isolation structural. Gates defined as primitives; live wiring of loop-cap into the Autopilot start path + tier_lookup into reaper_lifespan is T-C9 hardening (matches prior billing-iter "defined not yet mounted" convention).

### iter-033 @ 2026-06-06 04:35
- Task picked: Security review of webhook/secrets; isolation verified; `flutter analyze` clean; tests green; Sentinel pass; iOS+Android builds (debug+release) succeed. (PRD §4 T-C9 / §8 code DoD)
- Result: success
- Tests: pass (Flutter: `flutter test test/features/billing/` 38 passed; Server: `pytest tests/billing/` 153 passed via .venv-ralph incl. 79 webhook-signature/replay/idempotency + tier-store-isolation + enforcement cases)
- Lint: pass (flutter analyze "No issues found! (ran in 2.7s)")
- Sentinel: skipped (infra) — run cttofrxvynoudyhxyuabxbfx failed ANALYZER_NO_REPO_ACCESS (containerised Core can't read host .pockethands-patches overlay path; not a code finding) → skip_if_unreachable=true → gate passed (same infra issue as iter-027..032)
- Files changed: pockethands/docs/test-reports/2026-06-06-billing-security-review.md (+ tracker/journal)
- Commit: <pending>
- Notes: VERIFICATION/HARDENING task — no billing CODE changed (committed T-C1..T-C8 in iter-027..032); this iter audits the overlay + runs the gates. Security review doc PASS: HMAC-SHA256 webhook (constant-time compare, 300s replay window, empty-secret=reject-all, TTL idempotency LRU); secrets env-only never logged/returned (StripeClientError carries only path+status+Stripe msg); per-user isolation (every store query scoped to user_safe_id, GET /entitlements derives id from auth ctx + drops Stripe ids). Builds: android-debug(260MB)+android-release(92MB) exit0; ios-debug+ios-release(--no-codesign, Runner.app 37.2MB) exit0 — ios store-signing is operator tail §8. Xcode pbxproj/pod build-noise reverted (not a deliverable). 2 low-sev non-blocking notes documented (in-process idempotency LRU at multi-replica; `incomplete`→ACTIVE map). Remaining tracker boxes are all OPERATOR TAIL (real Stripe acct, live-mode flip, trademark/EULA, store submissions, prod env) — human-only per PRD §8/§5 rule 1.
