---
tags: [project-doc, openhandapp, gocode, commercial, stripe, billing, entitlements, launch, prd]
date: 2026-06-05
status: planned
issue: "GoCode — Commercial launch scaffolding (Stripe billing + entitlements + tier enforcement)"
origin: "Turns the pricing/payments decisions in GOCODE_BUSINESS_AND_GTM_NOTES.md (Free $0 / Pro $9 / Power $25, Stripe web checkout, hibernation enforcement) into buildable code. Marketing website is built+deployed separately (Vercel); this PRD is the in-app + server billing/entitlement plumbing."
depends_on:
  - GOCODE_BUSINESS_AND_GTM_NOTES.md   # pricing tiers + payment strategy (source of truth for numbers)
---

# PocketHands — Commercial Launch Scaffolding PRD

> **What this is.** The billing + entitlement + tier-enforcement code that turns
> GoCode from "free for everyone" into a launchable product with **Free / Pro / Power**
> tiers, paid via **Stripe web checkout** (no App Store cut at launch — see GTM §3).
> It implements the three "free tier survivable" protections from the GTM notes
> (idle hibernation, storage caps, per-tier loop caps) as actual gates.
>
> **NOT in scope here:** the marketing website (built + deployed to Vercel separately),
> and pure business-ops items (trademark, entity, EULA/privacy text, store listings) —
> those are operator tasks tracked in the GTM notes, listed in §8.
>
> **Numbers are owned by `GOCODE_BUSINESS_AND_GTM_NOTES.md`** — this PRD reads tier
> definitions from one config source so prices can change without code edits.
>
> **Author convention.** Ordered, independently-shippable tasks (T-C1…T-Cn), verify +
> commit each. Stripe is wired in **test/sandbox mode first** (live-mode flip is an
> operator step). **User does manual testing after ship; Ralph writes/runs tests.**

---

## 0. Source of truth for tiers (READ FIRST)
Tier definitions live in ONE server-side config (`billing/tiers.py` or equivalent),
seeded from the GTM notes:

| Tier | Price | Storage | Idle→hibernate | History | Concurrent loops | Private MCPs |
|---|---|---|---|---|---|---|
| **Free** | $0 | 1 GB | 10 min | 30-day rolling | 1 | no |
| **Pro** | $9/mo · $90/yr | 10 GB | 30 min | unlimited | 3 | yes |
| **Power** | $25/mo · $240/yr | 100 GB | always-warm | unlimited | 10 | yes |
| **Team/Ent** | contact | custom | custom | custom | custom | yes |

Every enforcement task reads from this config — never hard-code numbers in gates.

---

## 1. Current state — ground truth
- **No billing today** — everyone is effectively unlimited; `OPENHANDS_ALLOWED_GITHUB_LOGINS`
  gates *access*, not *tier*.
- **Idle reaper exists** (`idle_sandbox_l.py`, flag-gated) — the hibernation primitive
  is already built; this PRD makes thresholds **tier-aware** and turns it on.
- **Per-user isolation** is enforced (JWT `sub: github:<id>`); entitlements attach to
  the same identity.
- **Auth** is GitHub OAuth (30-day JWT). Billing identity = the same `github:<id>`.
- **No Stripe** integration anywhere yet.
- **Concurrent Autopilot loops** are not currently capped per tier.

---

## 2. Goals & non-goals

### Goals
- **G1. Stripe web checkout** (test mode first) for Pro/Power monthly+yearly, returning
  the user to the app via deep link; webhook-driven entitlement updates.
- **G2. Entitlement store + service** — server-side per-user `tier` + status (active/
  past_due/canceled), source-of-truth from Stripe webhooks, exposed to the app via an
  authenticated `GET /entitlements` and reflected in the UI.
- **G3. Tier enforcement gates** reading the §0 config: (a) **storage cap** +
  auto-archive, (b) **tier-aware idle→hibernate** thresholds (wire into the existing
  reaper), (c) **concurrent-loop cap** before starting a new Autopilot loop.
- **G4. In-app upgrade UX** — a "Plans" screen (Free/Pro/Power, monthly/yearly toggle),
  current-plan badge, "Manage billing" → Stripe customer portal, graceful gating
  prompts ("You're on Free — upgrade to run 3 loops").
- **G5. Free tier stays survivable** — a dormant Free user costs ~$0 (hibernation +
  caps proven by tests/limits), per GTM "secret weapon."

### Non-goals
- **N1.** App Store / Play IAP at launch (GTM §3 — Stripe web only; revisit later).
- **N2.** Per-action metering / overages (flat tiers; nothing to meter).
- **N3.** The marketing website (separate Vercel build/deploy).
- **N4.** Business-ops text/registration (trademark, entity, EULA — operator, §8).
- **N5.** Live-mode Stripe flip (operator step after test-mode verification).
- **N6.** Team/Enterprise self-serve (manual "contact us" at launch).

---

## 3. Architecture decisions
- **Stripe model:** Products = Pro, Power; each with monthly + yearly Prices. Use
  **Stripe Checkout** (hosted) for purchase + **Customer Portal** (hosted) for
  manage/cancel — minimal PCI surface, fastest to ship. Webhooks are the entitlement
  source of truth (`checkout.session.completed`, `customer.subscription.updated/deleted`,
  `invoice.payment_failed`).
- **Identity mapping:** Stripe `customer` ↔ `github:<id>` stored server-side; never
  trust client-asserted tier — always derive from the entitlement store.
- **Entitlement overlay:** new server overlay `.pockethands-patches/v0/openhands/server/billing/`
  (tiers config, entitlement store/model, Stripe webhook route, checkout/portal session
  routes, `GET /entitlements`). Baked into the image per the runbook (§2.5).
- **Secrets:** Stripe secret key + webhook signing secret via env (never committed;
  AGENTS.md rule 2). Test keys first.
- **Enforcement is server-side** (client can't be trusted); the app only *reflects*
  entitlements + prompts upgrades.

---

## 4. Task breakdown (ordered, each independently shippable)

### T-C1 — Tier config + entitlement store/model (no Stripe yet)
- `billing/tiers.py` seeded from §0; entitlement table keyed by `github:<id>`
  (tier, status, current_period_end, stripe_customer_id, stripe_subscription_id);
  default everyone → Free.
- **Verify:** unit tests for config load + entitlement CRUD; default-Free; isolation
  (one user's entitlement never reads another's).

### T-C2 — `GET /entitlements` + app reflection
- Authenticated endpoint returning the caller's tier + status + limits (from config).
  App fetches it on launch/settings; shows a current-plan badge.
- **Verify:** server test (auth required; returns caller's tier only). Widget test:
  badge renders per tier.

### T-C3 — Stripe checkout + customer-portal session routes (test mode)
- `POST /billing/checkout` (creates a Checkout Session for a chosen Price, returns URL)
  and `POST /billing/portal` (Customer Portal URL). Deep-link return into the app.
- **Verify:** unit tests with a mocked Stripe client (correct Price id per tier/cycle;
  success/cancel URLs set; no secret leakage).

### T-C4 — Stripe webhook → entitlement updates (the source of truth)
- `POST /billing/webhook` verifying the signing secret; handle
  `checkout.session.completed` (activate), `customer.subscription.updated` (tier/status),
  `customer.subscription.deleted` (→ Free), `invoice.payment_failed` (→ past_due).
- **Verify:** unit tests feeding signed sample events → entitlement store transitions;
  bad-signature rejected; idempotent on duplicate events.

### T-C5 — "Plans" screen + upgrade/manage UX
- Flutter Plans screen: Free/Pro/Power cards, monthly/yearly toggle, current-plan
  highlight, "Upgrade" → checkout URL, "Manage billing" → portal URL. Gating prompts
  reused app-wide ("Upgrade to run more loops").
- **Verify:** widget tests for card rendering, cycle toggle, current-plan highlight,
  CTA → service call (mock).

### T-C6 — Tier enforcement: concurrent-loop cap
- Before starting an Autopilot loop, check the user's tier loop-cap (1/3/10) from
  config; block + prompt upgrade past the cap.
- **Verify:** unit tests: at-cap blocks with upgrade prompt; under-cap allows; cap read
  from config (not hard-coded).

### T-C7 — Tier enforcement: tier-aware idle→hibernate (wire the reaper)
- Make the existing idle reaper read per-tier idle thresholds (Free 10m / Pro 30m /
  Power always-warm = never reap); enable it.
- **Verify:** unit/integration: reaper picks the right threshold per tier; Power never
  reaped; flag-off unchanged.

### T-C8 — Tier enforcement: storage cap + auto-archive
- Per-tier storage cap (1/10/100 GB) over chats+MemPalace+Obsidian+Sentinel state;
  enforce with auto-archive of oldest beyond cap (Free: 30-day rolling history too).
- **Verify:** unit tests: cap computed per tier; over-cap triggers archive; history
  window enforced for Free; isolation (per-user accounting).

### T-C9 — Hardening + docs + catalog flip
- End-to-end (test-mode) story doc; security review of webhook + secret handling;
  flip the catalog "Commercial launch scaffolding" entry to ✅ (code) with the
  live-mode flip noted as the operator asterisk.
- **Verify:** webhook security test (signature, replay); a "dormant Free user ~$0"
  assertion via the enforcement limits; catalog/docs updated.

---

## 5. Hard guardrails (for Ralph)
1. **TEST-MODE STRIPE ONLY + UNATTENDED-SAFE.** Wire everything with **fake/fixture
   keys** in code + tests — NO real Stripe account is required to complete any Ralph
   task here. The **live-mode flip + bank link + real product/price creation** is an
   OPERATOR step (§8), never automated. **Do NOT stop and wait for a human** at any
   point: if a task appears to need a real Stripe account/keys, that's a sign you've
   crossed into the operator tail — implement the code path against fixtures, mark the
   live-dependent verification `[DEFERRED — operator: real Stripe account]` in
   `.ralph/tracker.md`, and continue to the next task. The loop must never block waiting
   for Stripe credentials.
2. **NEVER COMMIT SECRETS** (AGENTS.md rule 2) — Stripe secret + webhook signing secret
   are env-only; tests use fakes/fixtures, not real keys.
3. **ENTITLEMENTS ARE SERVER-SIDE TRUTH** — the app reflects, it never asserts a tier.
   Webhooks are the source of truth; derive everything from the entitlement store.
4. **PER-USER ISOLATION** (rule 3) — entitlements keyed to `github:<id>`; never read
   across users; Stripe customer mapping is per-user.
5. **NUMBERS COME FROM CONFIG** (§0) — no hard-coded prices/caps in gates.
6. **DON'T BREAK FREE-FOR-EXISTING** — default tier is Free with working limits; no
   one is locked out by this landing. Gating prompts upgrade, never hard-stops core use.
7. **REUSE THE REAPER** — don't build a new hibernation system; make the existing one
   tier-aware (T-C7).
8. **OVERLAY DISCIPLINE** — server code as overlays under `.pockethands-patches/v0/`
   (runbook §2.5), baked at image build. BUILD SAFETY each task; ONE task = ONE commit.
9. **USER DOES MANUAL TESTING** — Ralph writes/runs unit/widget tests only.

---

## 6. Risks & mitigations
| Risk | Mitigation |
|---|---|
| Client spoofs a paid tier | Server-side entitlement store; webhooks are truth; client only reflects |
| Webhook forgery/replay | Verify signing secret; idempotent event handling (T-C4) |
| Secret leakage | Env-only; fixtures in tests; rule 2 enforced; security review T-C9 |
| Free tier costs money at scale | Tier-aware reaper + storage caps + loop caps (the GTM "three protections") |
| Locking out existing users | Default Free with usable limits; gating prompts, never hard-stops |
| App Store IAP policy concerns | Web checkout only at launch (GTM §3); revisit IAP later |
| Price changes need redeploys | All numbers in §0 config; change config, not gate code |

---

## 7. Testing strategy
- Unit + widget (Ralph), with a **mocked Stripe client** + **signed sample webhook
  events**; no live network. Manual E2E (real test-mode checkout → webhook →
  entitlement flip → gate behavior) is the **user's** job after ship.
- Isolation + "dormant Free ~$0" enforcement assertions are first-class.

---

## 8. Definition of done (code) + operator tail
**Code (Ralph):**
- [ ] Tier config + entitlement store; everyone defaults Free.
- [ ] `GET /entitlements` + app current-plan reflection.
- [ ] Stripe checkout + portal session routes (test mode); deep-link return.
- [ ] Webhook → entitlement transitions (active/past_due/canceled→Free), signed +
      idempotent.
- [ ] Plans screen + upgrade/manage UX + app-wide gating prompts.
- [ ] Enforcement: concurrent-loop cap, tier-aware idle→hibernate (reaper enabled),
      storage cap + auto-archive (+ Free 30-day history).
- [ ] Security review of webhook/secrets; isolation verified; `flutter analyze` clean;
      tests green; Sentinel pass; iOS+Android builds (debug+release) succeed.

**Operator tail (NOT Ralph — you, via agent-browser/dashboard):**
- [ ] Create Stripe account/products/prices (test → live), set webhook endpoint + secret.
- [ ] Flip Stripe to **live mode** + bank link.
- [ ] Trademark / entity / EULA + privacy policy text.
- [ ] App Store / Play submissions (web-checkout-compatible).
- [ ] Set prod env (Stripe live keys, webhook secret) on WSL + rebuild image (runbook).

---

## 9. After this PRD
With Offline Cache + Offline Ask + Free Cloud + Finish-the-Polish + Hybrid-Edit + THIS,
**both the app feature set AND the commercial plumbing are complete.** What remains is
purely the **operator tail above** (Stripe live flip, legal text, store listings, prod
env) + the standing **ops flags** (GitLab env, Sentinel multi-tenant, FCM prod keys).
No app-feature work left.