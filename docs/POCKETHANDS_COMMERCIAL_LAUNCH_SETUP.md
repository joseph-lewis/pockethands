# PocketHands — Commercial Launch Setup (Accounts + Billing + Landing Page)

> **Status:** Draft for Ralph (queued 2026-05-25). HIGH-STAKES PRD —
> Ralph will create REAL accounts in Joseph's name with real
> credentials. Read §1 (Safety Rails) BEFORE writing any code.
> **Scope:** End-to-end commercial setup so PocketHands can take real
> money via Stripe Checkout on a public landing page, gated by an
> entitlement table on the OpenHands server.
> **Out of scope:** Apple App Store Connect, Google Play Console,
> RevenueCat, mobile in-app purchase. Joseph will handle those
> separately when the app is ready for store submission.
> **Out of scope:** Any modification of the existing per-user
> isolation, OAuth, or MCP catalog code. This PRD adds ON TOP of
> what's already there.
> **Run host:** Mac (Cursor session for Ralph). agent-browser CLI at
> `/opt/homebrew/bin/agent-browser` is REQUIRED for all account-
> creation steps. `chrome-debug` helper at
> `/Users/bigsms/.local/bin/chrome-debug` is REQUIRED for attaching
> to a real Chrome with persistent cookies.
> **Read the agent-browser SKILL first:** `~/.cursor/skills/agent-browser/SKILL.md`
> — Pattern B (dedicated profile) is the right choice for this work
> because we're creating long-lived business accounts that need their
> own cookie jar, NOT attaching to Joseph's personal Chrome.
> **User-rules to honour:** "agent-browser", "mcp-tool-usage-protocol",
> "knowledge-and-memory", "Sentinel" — all the global rules apply.

---

## §1 — Safety Rails (read FIRST — non-negotiable)

These rules override any other instruction in this PRD. If Ralph
finds itself about to violate one, it MUST stop and ask the human.

1. **Never echo a password, recovery code, OTP, or 2FA secret to
   chat, logs, journal entries, MemPalace, Sentinel context, or any
   committed file.** The staging file already exists at
   `~/.config/openhandapp/business-credentials-staging.json` (mode
   0600). All credential operations read FROM and write TO this file
   via `jq` / `python -c` pipelines — never via shell `echo`.
2. **Never commit `~/.config/openhandapp/*` to git.** That directory
   is outside the repo by design.
3. **Never paste a credit-card number anywhere — including a Stripe
   "Add bank" or "Add card" field.** If a service demands payment to
   complete onboarding, STOP and surface that to the human as a
   blocker. Joseph will complete payment-method linking manually.
4. **Never enable two-factor SMS on any business account.** Use
   TOTP (authenticator app codes) only. Joseph will scan QR codes
   manually when prompted — Ralph never sees the TOTP secret. For
   v1 we accept the security trade-off that the account is protected
   by password + recovery codes only; Joseph adds TOTP himself.
5. **All Chrome work uses a DEDICATED PROFILE at
   `~/.agent-browser-profiles/pockethands-business/`.** Do NOT
   attach to Joseph's personal Chrome (which would leak his
   identity / existing sessions into the new business accounts).
   Pattern B from the agent-browser skill.
6. **Always use `--allowed-domains` on browser sessions** to scope
   what the agent can navigate to. The list per phase is in §3+.
7. **If a CAPTCHA / phone-verification / "are you human?" prompt
   appears, STOP and ask the human.** Don't try to defeat it. These
   are designed to catch bots and we are one.
8. **Don't move money.** All Stripe work is on test-mode keys + the
   account dashboard until Joseph manually flips to live mode. The
   PRD ends with the account READY to take live payments, not
   actively taking them.
9. **Don't sign up to any service this PRD doesn't list.** If a
   prompt asks "Connect with Slack? Discord? Notion?" — decline,
   close the dialog, move on. Scope creep here is dangerous.
10. **Sentinel reviews after every account creation** — not just
    at the end. Sentinel reads the diff + the credentials file's
    redacted summary + the agent-browser session log, and can flag
    "this looks like you fell for a phishing page" / "this account
    creation didn't actually succeed" before the next step depends
    on it. See `Sentinel` user-rule for the protocol.

---

## §2 — What "done" looks like

When this PRD finishes cleanly, Joseph will have:

1. A new Gmail account `pockethands.app@gmail.com` (or `.io` / `.dev`
   fallback if `.app` is taken — see §3.1) used for ALL business
   correspondence.
2. A real Stripe account in **test mode** (live-mode pending
   Joseph's bank verification — Ralph leaves it test-mode for safety
   per Safety Rail #8), with one Product called "PocketHands Pro"
   and two Prices: $12/month and $120/year.
3. A new GitHub organisation `pockethands` (owned by the business
   Gmail), used to host the public landing-page repo.
4. A public landing page at `https://pockethands.app` (or fallback
   domain), deployed via Cloudflare Pages from the new GitHub org's
   `pockethands/landing` repo. Page content: hero, pricing, FAQ,
   "Sign up" button → Stripe Checkout.
5. A Cloudflare account that owns the domain `pockethands.app`,
   with DNS pointing at Cloudflare Pages.
6. A `legal/` folder in the landing repo containing draft Privacy
   Policy and Terms of Service (templated, with placeholders for
   Joseph to fill in his legal jurisdiction).
7. An "entitlements" table on the OpenHands server
   (`/data/openhands/entitlements.db`) and three new server
   endpoints:
   - `POST /api/v1/billing/stripe-webhook` — receives Stripe
     `checkout.session.completed` events, sets the user's
     entitlement
   - `GET /api/users/me/entitlements` — user reads their own
     entitlements
   - `POST /api/v1/admin/entitlements/{user_safe_id}` — admin
     manually grants/revokes entitlements (for support requests)
8. A wiring layer that turns the `community_submit` entitlement
   into membership of `OH_MCP_COMMUNITY_SUBMITTERS` automatically
   (replacing the env-var allowlist gate from the sibling Community
   MCP PRD).
9. A populated credentials file at
   `~/.config/openhandapp/business-credentials.json` (mode 0600)
   with every account's email, password reference, recovery codes,
   API keys (test mode), and creation timestamps.
10. A `pockethands/docs/COMMERCIAL_LAUNCH_RUNBOOK.md` written by
    Ralph that explains how Joseph completes the manual steps that
    remain (bank linking on Stripe, TOTP scan-in on all accounts,
    flipping Stripe to live mode, App Store stuff later).

---

## §3 — Phase A — Google account creation (PRECEDES all other phases)

Every other account in this PRD uses the business Gmail as its
recovery email + sign-up address, so this MUST go first.

### 3.1 — Pick the local-part

Try `pockethands.app@gmail.com` first. Gmail rejects dots and ignores
them, so `pockethandsapp@gmail.com` is the same address — Ralph
should pick whichever Gmail accepts during signup. If both forms are
unavailable, fall back to:
- `pockethands.io@gmail.com`
- `pockethands.dev@gmail.com`
- `getpockethands@gmail.com`
- `try.pockethands@gmail.com`

Whichever succeeds gets written to
`business-credentials-staging.json` under `accounts_created.google.email`.

### 3.2 — Browser strategy

Pattern B from agent-browser skill — dedicated profile.

```bash
PROFILE=~/.agent-browser-profiles/pockethands-business
mkdir -p "$PROFILE"
# Headed first run so Ralph can see CAPTCHAs if they appear:
agent-browser --profile "$PROFILE" --headed \
  --allowed-domains "accounts.google.com,*.google.com,*.gstatic.com,*.googleusercontent.com" \
  open https://accounts.google.com/signup
```

### 3.3 — Form values

Read the pre-generated password from staging:
```bash
GMAIL_PW=$(jq -r '.passwords_pregenerated.google_account' ~/.config/openhandapp/business-credentials-staging.json)
# DO NOT echo $GMAIL_PW anywhere. Pipe it directly via `agent-browser fill`.
```

| Field | Value |
|---|---|
| First name | PocketHands |
| Last name | App |
| Birthday | 1990-01-01 (a real adult DOB; doesn't matter beyond passing the age check) |
| Gender | Prefer not to say |
| Username | (per §3.1) |
| Password | (from staging) |
| Recovery email | `joseph.evan.lewis@gmail.com` (Joseph's existing personal Gmail) |
| Recovery phone | SKIP if possible — Google often allows. If MANDATORY, STOP and ask Joseph to provide a phone number for SMS verification (he must enter it himself; Ralph never sees it). |

### 3.4 — On success

1. Capture the recovery codes Google shows once (a 10-digit grid).
2. Write them to staging via `jq --arg ...` — never `echo`.
3. Take a final screenshot, save to
   `pockethands/docs/launch-evidence/gmail-account-created.png`.
4. Sign out cleanly (so the next phase starts with a clean cookie
   jar — Stripe should see itself being created by "PocketHands App"
   not by a logged-in `pockethands.app@gmail.com`).
5. Update staging: `.accounts_created.google = {email, created_at,
   recovery_email, has_recovery_codes: true}` (NOT the password —
   that stays in `passwords_pregenerated`).

### 3.5 — Sentinel checkpoint

After §3.4, call `sentinel_review` with `taskPrompt: "Created Google
account for PocketHands business"`, `agentSummary` listing exactly
what was done, and the agent-browser session log. Sentinel will flag
e.g. "you didn't actually complete the signup, you stopped at the
phone-verification screen" — that's a real failure mode this catches.

---

## §4 — Phase B — Cloudflare account + domain registration

We do Cloudflare BEFORE Stripe because Stripe's account onboarding
asks for a business website URL — better to have the domain owned
already.

### 4.1 — Create Cloudflare account

Pattern B again. New browser session (don't share cookies with the
Google signup — separation of identity is the whole point).

```bash
agent-browser --profile ~/.agent-browser-profiles/pockethands-business \
  --headed \
  --allowed-domains "cloudflare.com,*.cloudflare.com,dash.cloudflare.com" \
  open https://dash.cloudflare.com/sign-up
```

| Field | Value |
|---|---|
| Email | (the new business Gmail from §3) |
| Password | (from staging `.passwords_pregenerated.cloudflare_account`) |

Cloudflare sends a verification email — Ralph opens the business
Gmail in another tab (`agent-browser ... open https://mail.google.com`),
finds the verification link, clicks it. Tab management:
- Tab 1: Cloudflare signup
- Tab 2: Gmail (logged into business account)

### 4.2 — Register the domain

Inside Cloudflare → "Register Domain" → search `pockethands.app`.

**Cost gate:** `.app` domains are ~$12/year via Cloudflare
Registrar (no markup). If `pockethands.app` is taken, fall back to:
- `pockethands.io` (~$32/year)
- `pockethands.dev` (~$12/year)
- `pockethandsapp.com` (~$10/year)

Pick the cheapest available `.app` / `.dev` first. Avoid `.com`
unless `pockethands*.com` is the only option.

**Payment:** Cloudflare requires a credit card on file BEFORE
registration. Per Safety Rail #3, Ralph DOES NOT enter card details.
Action: STOP at the payment prompt, capture a screenshot, write to
`pockethands/docs/launch-evidence/cloudflare-needs-payment.png`, and
surface in the loop's tracker as `human-needed: Cloudflare payment
method`. Continue with Phase C (Stripe) in parallel — that doesn't
need the domain yet.

When Joseph adds the card manually, he comments in the chat or in a
file at `~/.config/openhandapp/cloudflare-card-added.flag` (any
content). The next loop iter detects the flag, resumes registration.

### 4.3 — On success

- Update staging: `.accounts_created.cloudflare = {email, domain,
  registered_at, account_id}`
- Take screenshot → `pockethands/docs/launch-evidence/cloudflare-domain-registered.png`
- Move to §5

### 4.4 — Sentinel checkpoint

Same pattern as §3.5. Sentinel will catch e.g. "you registered the
domain to Joseph's personal email by mistake" or "the registration
isn't actually complete, it's pending DNS propagation".

---

## §5 — Phase C — Stripe account creation

### 5.1 — Sign up

```bash
agent-browser --profile ~/.agent-browser-profiles/pockethands-business \
  --headed \
  --allowed-domains "stripe.com,*.stripe.com,dashboard.stripe.com" \
  open https://dashboard.stripe.com/register
```

| Field | Value |
|---|---|
| Email | (business Gmail from §3) |
| Full name | PocketHands App / Joseph Lewis (real name required by Stripe AML rules) |
| Password | (from staging `.passwords_pregenerated.stripe_account`) |
| Country | New Zealand (per Joseph's location — confirmed in AGENTS.md context: Tailscale + WSL setup) |

Stripe sends a verification email — same Gmail-tab trick as §4.1.

### 5.2 — Business onboarding

Stripe asks for business details. Use:

| Field | Value |
|---|---|
| Business type | Individual / Sole trader (Joseph can convert to a company later) |
| Business website | `https://pockethands.app` (or fallback from §4.2). If Cloudflare blocked on payment, use `https://github.com/pockethands` as a placeholder. |
| Product description | "Mobile-first AI coding assistant that lets developers run agentic coding sessions from their phone via a self-hosted OpenHands backend. Subscription-based access to community MCP tooling submissions." |
| Industry | Software / SaaS |
| Statement descriptor | `POCKETHANDS` (12 chars max, this is what appears on bank statements) |

**Bank account linking — STOP HERE per Safety Rail #3.** Ralph
saves the onboarding state and exits to test-mode dashboard. The
test-mode API keys ARE usable without bank linking.

### 5.3 — Capture test-mode API keys

Navigate to Developers → API Keys → test mode.

| Key | Where to write it |
|---|---|
| Publishable key (`pk_test_...`) | `business-credentials-staging.json` → `.accounts_created.stripe.test_publishable_key` |
| Secret key (`sk_test_...`) | Same file → `.accounts_created.stripe.test_secret_key` |

These are read once and copied via `agent-browser eval` (NOT printed
to chat). The "Reveal" button in the dashboard shows them — capture
via DOM read.

### 5.4 — Create the Product + Prices

Navigate to Products → "Add product" (still in test mode).

| Field | Value |
|---|---|
| Name | PocketHands Pro |
| Description | "Submit custom MCPs to the community catalog. Priority support. Increased compute caps." |
| Pricing model | Recurring |
| Price 1 | $12.00 USD / month |
| Price 2 | $120.00 USD / year (= 2 months free) |

Capture the resulting `price_xxx` IDs into staging under
`.accounts_created.stripe.prices = {monthly, yearly}`.

### 5.5 — Set up the webhook endpoint

Navigate to Developers → Webhooks → "Add endpoint".

| Field | Value |
|---|---|
| Endpoint URL | `https://oh.jeltechsolutions.com/api/v1/billing/stripe-webhook` |
| Events to send | `checkout.session.completed`, `customer.subscription.updated`, `customer.subscription.deleted`, `invoice.payment_failed` |
| API version | Latest |

Capture the **signing secret** (`whsec_...`) into staging under
`.accounts_created.stripe.test_webhook_secret`. This is the
single most security-sensitive value in this PRD — without it the
server cannot verify webhook authenticity. Write it via `jq --arg`,
not `echo`.

### 5.6 — Sentinel checkpoint

Same pattern. Sentinel will catch e.g. "the webhook is pointing at
prod URL but you saved a test-mode signing secret" — a real failure
mode.

---

## §6 — Phase D — GitHub organisation

### 6.1 — Why a new org

So `pockethands/landing` repo isn't tangled with Joseph's personal
account, doesn't show his other repos, and can have separate access
controls when collaborators join later.

### 6.2 — Create the org

```bash
agent-browser --profile ~/.agent-browser-profiles/pockethands-business \
  --headed \
  --allowed-domains "github.com,*.github.com,*.githubusercontent.com" \
  open https://github.com/account/organizations/new
```

Wait — GitHub requires you to be signed in as a user before creating
an org. So FIRST create a user account `pockethands-app` (or similar)
using the business Gmail + `passwords_pregenerated.github_org_account`,
THEN create the org `pockethands` owned by that user.

User account values:

| Field | Value |
|---|---|
| Username | `pockethands-app` (fallback: `pockethandsapp`, `pockethands-team`) |
| Email | (business Gmail from §3) |
| Password | (from staging) |

After email-verification round-trip (same Gmail-tab trick), create
the org:

| Field | Value |
|---|---|
| Org name | `pockethands` |
| Contact email | (business Gmail) |
| Plan | Free |

### 6.3 — Create the landing repo

Inside the new org → New repository → name `landing` → public →
add a `.gitignore` for "Node" → MIT licence → create.

Capture the clone URL into staging under
`.accounts_created.github_org.landing_repo_url`.

### 6.4 — Generate a deploy token

For Cloudflare Pages to pull this repo: create a fine-grained PAT
scoped to `pockethands/landing` with read-only contents access.

Capture into staging under
`.accounts_created.github_org.cloudflare_pages_pat` (mode 0600 still
guards it). Token expires in 90 days — note this in the runbook.

### 6.5 — Sentinel checkpoint

Same pattern.

---

## §7 — Phase E — Landing page (code only, no browser work)

This phase is pure code — Ralph's comfort zone. NO agent-browser
needed.

### 7.1 — Tech choice

**Astro** + **Tailwind CSS** + **Stripe Checkout** (no React, no
Next.js — keep it static + fast). Cloudflare Pages builds Astro
natively. Rationale: landing pages don't need React; Astro ships
zero JS by default; Cloudflare's free tier handles 100k requests/day
which is plenty for a v1 launch.

### 7.2 — File layout

Clone the new `pockethands/landing` repo to a local working dir
(NOT inside the OpenHandApp repo — separate concern). Use
`/Users/bigsms/src/Projects/pockethands-landing/`.

```
pockethands-landing/
  astro.config.mjs
  package.json
  tailwind.config.mjs
  src/
    pages/
      index.astro              # Hero, pricing, FAQ
      privacy.astro            # Privacy policy
      terms.astro              # Terms of service
      success.astro            # Stripe success redirect
      cancelled.astro          # Stripe cancel redirect
    components/
      Hero.astro
      Pricing.astro
      Faq.astro
      Footer.astro
    layouts/
      Base.astro
    styles/
      global.css
  public/
    favicon.svg
    og-image.png               # 1200x630 for social previews
  legal/
    privacy-policy-template.md # source markdown for the policy
    terms-of-service-template.md
  functions/                   # Cloudflare Pages Functions (serverless)
    api/
      create-checkout-session.ts  # POST → returns Stripe Checkout URL
  README.md
  .github/workflows/
    deploy.yml                 # Auto-deploy to Cloudflare Pages on push to main
```

### 7.3 — Page content briefs

Ralph writes the actual copy following this brief (don't quote the
brief verbatim — write fresh marketing copy):

**Hero** (above-the-fold):
- Headline: "Code from anywhere. Your phone is now your IDE."
- Subhead: "PocketHands is a mobile-first AI coding assistant. Run real agentic coding sessions from your phone, watch, or any device — your private server does the heavy lifting."
- CTA: "Start Free" → scrolls to pricing
- Secondary CTA: "View on GitHub" → `https://github.com/pockethands/landing` (or the future public OpenHandApp repo)
- Visual: a placeholder (Joseph will replace) — for now, a phone-shaped SVG with a code-editor mock inside

**Pricing** (three cards):

| Card | Price | Tagline | Features (5 bullets each) |
|---|---|---|---|
| Free | $0 | "For trying it out" | BYO LLM key, 1 project, browse community MCPs, GitHub OAuth, basic support |
| Pro ⭐ | $12 / mo or $120 / yr | "For working devs" | Everything in Free + submit community MCPs + priority queue + 10 concurrent MCPs + email support |
| Power | "Contact us" | "For teams + power users" | Pro + private MCPs + self-host bundle + team workspace + SSO (coming) |

The Pro card has a "Subscribe" button → POSTs to
`/api/create-checkout-session` (Cloudflare Pages Function) which
calls Stripe's API to create a Checkout Session and returns its URL,
then `window.location` redirects.

The Free card has a "Get started" button → links to a "How to
self-host or sign in" doc page (placeholder for now).

The Power card has a "Contact us" button → `mailto:hello@pockethands.app`
(set up via Cloudflare Email Routing in §8.3).

**FAQ** (six entries minimum):
- "How is this different from Cursor / Copilot?"
- "Do I pay for AI tokens too?" → "No. You bring your own Claude / OpenAI API key — we don't take a cut on LLM usage."
- "Where does my code run?"
- "Can I host this myself?"
- "Is there a free plan?"
- "What happens if I cancel?"

**Footer**:
- Links: Privacy, Terms, GitHub, Contact
- Copyright: © 2026 PocketHands

### 7.4 — Stripe Checkout function

`functions/api/create-checkout-session.ts`:

```typescript
// Cloudflare Pages Function — POST /api/create-checkout-session
// Body: { priceId: 'price_xxx' }   (one of the two prices from §5.4)
// Returns: { url: 'https://checkout.stripe.com/...' }
export const onRequestPost: PagesFunction<{ STRIPE_SECRET_KEY: string }> = async ({ request, env }) => {
  const { priceId } = await request.json();
  const ALLOWED_PRICES = new Set([
    env.STRIPE_PRICE_PRO_MONTHLY,
    env.STRIPE_PRICE_PRO_YEARLY,
  ]);
  if (!ALLOWED_PRICES.has(priceId)) {
    return new Response('Invalid priceId', { status: 400 });
  }

  const params = new URLSearchParams({
    'mode': 'subscription',
    'line_items[0][price]': priceId,
    'line_items[0][quantity]': '1',
    'success_url': 'https://pockethands.app/success?session_id={CHECKOUT_SESSION_ID}',
    'cancel_url': 'https://pockethands.app/cancelled',
    'client_reference_id': '{{user_github_id}}',  // filled by the front-end if signed-in
    'allow_promotion_codes': 'true',
  });

  const r = await fetch('https://api.stripe.com/v1/checkout/sessions', {
    method: 'POST',
    headers: {
      'Authorization': `Bearer ${env.STRIPE_SECRET_KEY}`,
      'Content-Type': 'application/x-www-form-urlencoded',
    },
    body: params,
  });
  if (!r.ok) return new Response('Stripe error', { status: 502 });
  const j: any = await r.json();
  return Response.json({ url: j.url });
};
```

Three env vars to set on Cloudflare Pages (encrypted at rest):
- `STRIPE_SECRET_KEY` — test mode for now
- `STRIPE_PRICE_PRO_MONTHLY` — from §5.4
- `STRIPE_PRICE_PRO_YEARLY` — from §5.4

### 7.5 — Legal docs (TEMPLATE — Joseph fills in jurisdiction)

`legal/privacy-policy-template.md`:
- Standard SaaS privacy policy template (Ralph writes a 1500-word
  policy from scratch covering: data collected, how it's used, third
  parties (Stripe, Cloudflare, GitHub, Anthropic/OpenAI for LLM
  calls), retention, deletion rights, contact email,
  GDPR/CCPA carve-outs)
- Placeholders: `{{COMPANY_LEGAL_NAME}}`, `{{COMPANY_ADDRESS}}`,
  `{{EFFECTIVE_DATE}}`, `{{JURISDICTION}}`

`legal/terms-of-service-template.md`:
- Standard SaaS ToS template (~2000 words): acceptable use, payment
  terms, termination, IP, warranty disclaimer, limitation of
  liability, governing law, dispute resolution
- Same placeholders

**Both files include a banner at the top:** "DRAFT — review with a
lawyer before publishing. The {{...}} placeholders MUST be filled
before launch."

The PRD does NOT require these to be publicly visible at launch.
Joseph reviews + fills placeholders + publishes them later.

### 7.6 — Deploy to Cloudflare Pages

Once the repo has the above files committed + pushed:
1. Cloudflare dashboard → Pages → "Create application" → "Connect
   to Git" → install Cloudflare's GitHub App on the `pockethands`
   org → select `landing` repo.
2. Build settings: Astro framework preset (Cloudflare auto-detects).
3. Environment variables: set the three from §7.4 in the Pages
   dashboard.
4. Production branch: `main`.
5. First deploy completes → temporary URL `pockethands.pages.dev`.

### 7.7 — Custom domain

If Cloudflare domain registration is unblocked (Joseph added the
card per §4.2):
- Pages → Custom domains → add `pockethands.app`
- Cloudflare auto-configures DNS (since the domain is on Cloudflare)
- Pages auto-issues a TLS cert (Universal SSL)
- Site live at `https://pockethands.app` within ~5 minutes

If Cloudflare is still blocked: skip custom domain, site live at
`pockethands.pages.dev` for now. Joseph swaps when domain is ready.

### 7.8 — Sentinel checkpoint

Sentinel reviews the whole landing-page repo as one unit. Critical
things to catch: hard-coded secrets in committed files (there
shouldn't be any — all secrets come from Pages env vars), CSP
weaknesses, mobile-viewport issues in the Astro layout, dead links
in the footer.

---

## §8 — Phase F — Email routing

### 8.1 — Why

The business needs `hello@pockethands.app`, `support@pockethands.app`,
`billing@pockethands.app`. Real Workspace costs $7/user/mo and is
overkill for v1. Cloudflare Email Routing is FREE and forwards to
the business Gmail.

### 8.2 — Set up routing

Inside Cloudflare → Email → Email Routing → Enable.

Verify the domain (MX records auto-added by Cloudflare). Then add
routes:

| Custom address | Forwards to |
|---|---|
| `hello@pockethands.app` | (business Gmail from §3) |
| `support@pockethands.app` | (business Gmail) |
| `billing@pockethands.app` | (business Gmail) |
| `*@pockethands.app` (catch-all) | (business Gmail) |

Cloudflare sends a verification email to the destination — Ralph
clicks the confirm link via the Gmail tab.

### 8.3 — Test

Send a test email from a different account (use Joseph's personal
Gmail via `agent-browser ... open https://mail.google.com`) to
`hello@pockethands.app`. Confirm it arrives in the business Gmail.
Screenshot proof to `pockethands/docs/launch-evidence/email-routing-works.png`.

### 8.4 — If §4.2 blocked

If the domain registration is still blocked on Joseph's card, skip
this phase. Surface as `human-needed` and continue. Email routing
is non-blocking for the Stripe + landing-page deploy on
`pockethands.pages.dev`.

---

## §9 — Phase G — OpenHands server entitlements (CODE)

This is the server-side wiring that turns "Stripe says they paid"
into "the user can submit community MCPs". Pure Python work in
`.pockethands-patches/v0/` — agent-browser not needed.

### 9.1 — New SQLite table

Path: `/data/openhands/billing/entitlements.db` (parent dir 0700).

```python
# .pockethands-patches/v0/openhands/server/billing/models.py
class UserEntitlement(Base):
    __tablename__ = 'user_entitlements'
    user_safe_id     = Column(String, nullable=False, index=True)
    entitlement      = Column(String, nullable=False)        # e.g. 'community_submit', 'pro_tier'
    granted_at       = Column(DateTime(timezone=True), nullable=False)
    expires_at       = Column(DateTime(timezone=True), nullable=True)
    source           = Column(String, nullable=False)        # 'stripe' | 'admin' | 'beta'
    stripe_subscription_id = Column(String, nullable=True)
    stripe_customer_id     = Column(String, nullable=True)
    last_updated_at  = Column(DateTime(timezone=True), nullable=False)
    PrimaryKeyConstraint('user_safe_id', 'entitlement')
```

Migrations: alembic 011 creates the table. Idempotent — if the table
already exists, no-op.

### 9.2 — New endpoints

```
.pockethands-patches/v0/openhands/server/billing/
  __init__.py
  models.py
  schemas.py
  storage.py          # CRUD on UserEntitlement
  stripe_webhook.py   # POST /api/v1/billing/stripe-webhook
  routes_user.py      # GET /api/users/me/entitlements
  routes_admin.py     # POST /api/v1/admin/entitlements/{user_safe_id} grant/revoke
  config.py           # env: STRIPE_WEBHOOK_SECRET, STRIPE_SECRET_KEY
  README.md
```

### 9.3 — Webhook handler

`POST /api/v1/billing/stripe-webhook`:
1. Read raw body + `Stripe-Signature` header.
2. Verify signature against `STRIPE_WEBHOOK_SECRET` (use `stripe`
   library's `stripe.Webhook.construct_event` — add `stripe>=8.0.0`
   to the OpenHands container's requirements via a tiny `pyproject`
   overlay).
3. Branch on event type:
   - `checkout.session.completed` → look up Stripe Customer's
     metadata for `user_safe_id` (which the landing page passes via
     `client_reference_id` from §7.4), grant `community_submit`
     entitlement with `expires_at = subscription.current_period_end`.
   - `customer.subscription.updated` → refresh `expires_at`.
   - `customer.subscription.deleted` → set `expires_at = now()`
     (entitlement effectively revoked).
   - `invoice.payment_failed` → log only (Stripe handles retry +
     dunning emails).
4. Return 200 quickly (under 5s). Stripe retries on non-2xx.

The handler MUST be idempotent — Stripe occasionally re-delivers
events. Use the event's `id` as a dedup key in a small in-memory
LRU + a 1-hour expiry.

### 9.4 — Replace the env-var gate

In the sibling Community MCP PRD (`POCKETHANDS_COMMUNITY_MCP_CATALOG.md`)
§2.4, the submitter gate is an env var `OH_MCP_COMMUNITY_SUBMITTERS`.

This PRD REPLACES that gate with a database lookup:

```python
# .pockethands-patches/v0/openhands/server/mcp_community/config.py
# Replace _is_submitter_allowed(user_safe_id) with:
def is_submitter_allowed(user_safe_id: str) -> bool:
    from openhands.server.billing.storage import has_entitlement
    return has_entitlement(user_safe_id, 'community_submit')
```

The env var is now a FALLBACK only (set
`OH_MCP_COMMUNITY_SUBMITTERS_FALLBACK=joseph-lewis,iworkr` to grant
those users regardless of DB state — useful for the founders + early
testers). Document the precedence in the README.

### 9.5 — User-facing endpoint

`GET /api/users/me/entitlements` returns:
```json
{
  "entitlements": [
    {
      "name": "community_submit",
      "granted_at": "...",
      "expires_at": "...",
      "source": "stripe"
    }
  ]
}
```

So the Flutter app (future PRD) can show the user's subscription
status.

### 9.6 — Admin endpoint

`POST /api/v1/admin/entitlements/{user_safe_id}`:
- Body: `{entitlement: 'community_submit', action: 'grant'|'revoke', expires_at?: ISO8601, reason: string}`
- Admin allowlist same as existing `OH_ADMIN_USER_SAFE_IDS`
- Audit-logs every change to journal.

Used for: support cases ("I paid but my account didn't unlock"),
comping early users, revoking abusive accounts.

### 9.7 — Tests

`.pockethands-patches/v0/tests/billing/`:
- `test_stripe_webhook.py` — signature verification (good + bad
  signatures), event dispatch, idempotency
- `test_entitlements_storage.py` — CRUD, expiry semantics
- `test_routes_user.py` — per-user isolation (A cannot see B's
  entitlements)
- `test_routes_admin.py` — admin allowlist enforcement
- `test_community_integration.py` — `is_submitter_allowed` reads
  from DB; flipping a row flips the gate

NO real Stripe API calls in tests — `stripe` library is mocked.

### 9.8 — Sentinel checkpoint

Sentinel sees ALL of these files in one review. Critical things to
catch: signature verification bypass, missing `with_loader_criteria`
user_id filtering (T-A2 pattern), webhook handler that does work
synchronously and times out Stripe's 5s budget.

---

## §10 — Phase H — Final credentials consolidation

### 10.1 — Final credentials file

Move from staging to final:

```bash
python3 - <<'PY'
import json, os
staging = os.path.expanduser('~/.config/openhandapp/business-credentials-staging.json')
final   = os.path.expanduser('~/.config/openhandapp/business-credentials.json')
with open(staging) as f:
    data = json.load(f)
data['_finalised_at'] = '2026-05-25T...'   # actual UTC time
data['_finalised_by'] = 'ralph'
data['_note'] = 'Final business credentials for PocketHands. DO NOT COMMIT. DO NOT ECHO. To read a single field: `jq -r .accounts_created.google.email business-credentials.json`'
with open(final, 'w') as f:
    json.dump(data, f, indent=2)
os.chmod(final, 0o600)
print(f"Wrote {final}")
PY
```

Then DELETE the staging file:
```bash
shred -u ~/.config/openhandapp/business-credentials-staging.json 2>/dev/null \
  || rm -f ~/.config/openhandapp/business-credentials-staging.json
```

### 10.2 — README

`pockethands/docs/COMMERCIAL_LAUNCH_RUNBOOK.md` (NEW file, Ralph
writes) — single source of truth for the human-still-needs-to-do
list:

1. **Bank link Stripe** — open Stripe dashboard, complete bank
   account verification. Until done: test-mode only.
2. **Add Cloudflare card** (if §4.2 was blocked) — complete domain
   registration.
3. **Flip Stripe to live mode** — only after bank link + landing
   page reviewed + ToS published. Rotate the keys (live keys differ
   from test keys); update Cloudflare Pages env vars; update OpenHands
   server env vars (`STRIPE_WEBHOOK_SECRET`, `STRIPE_SECRET_KEY`).
4. **Set up TOTP 2FA** on all four accounts (Google, Stripe, GitHub,
   Cloudflare). Scan QR codes into Joseph's 1Password or Authy.
5. **Fill legal placeholders** in `privacy-policy-template.md` and
   `terms-of-service-template.md`; publish under `/privacy` and
   `/terms`.
6. **Add OG image** — replace the placeholder `og-image.png` with a
   real social preview (1200×630).
7. **Test end-to-end** — sign up via the landing page using a test
   Stripe card (`4242 4242 4242 4242`), confirm the webhook fires,
   confirm the user's `community_submit` entitlement appears,
   confirm the user can now submit a community MCP.
8. **Apple App Store** (deferred — separate PRD).

### 10.3 — Sentinel final review

`sentinel_review` on the full PRD's diff + the runbook + the
credentials file's REDACTED summary (keys present, values hidden).
This is the "final commit" check before declaring done.

---

## §11 — File layout (final state Ralph must produce)

```
OpenHandApp/   (this repo)
  .pockethands-patches/v0/
    openhands/server/billing/
      __init__.py
      models.py
      schemas.py
      storage.py
      stripe_webhook.py
      routes_user.py
      routes_admin.py
      config.py
      README.md
    openhands/server/mcp_community/
      config.py                     # MODIFIED — DB-based gate replaces env
    alembic/versions/
      011_user_entitlements.py
    tests/billing/
      __init__.py
      conftest.py
      test_stripe_webhook.py
      test_entitlements_storage.py
      test_routes_user.py
      test_routes_admin.py
      test_community_integration.py
  pockethands/docs/
    COMMERCIAL_LAUNCH_RUNBOOK.md     # NEW — human-still-needs-to-do list
    launch-evidence/                 # NEW — screenshots from agent-browser
      gmail-account-created.png
      cloudflare-domain-registered.png  (or cloudflare-needs-payment.png)
      stripe-account-created.png
      stripe-product-created.png
      stripe-webhook-configured.png
      github-org-created.png
      landing-page-deployed.png
      email-routing-works.png  (or skip if §8.4 blocked)

~/.config/openhandapp/
  business-credentials.json         # NEW — chmod 600, never committed

~/src/Projects/pockethands-landing/  (NEW separate repo, owned by github.com/pockethands org)
  astro.config.mjs
  package.json
  tailwind.config.mjs
  src/   (...as per §7.2)
  functions/api/create-checkout-session.ts
  legal/
    privacy-policy-template.md
    terms-of-service-template.md
  .github/workflows/deploy.yml
  README.md

~/.agent-browser-profiles/pockethands-business/  (NEW profile dir)
```

---

## §12 — Implementation order

1. **§3 Phase A — Google account** (precedes everything; blocking)
2. **§4 Phase B — Cloudflare account** (domain registration may pause for card)
3. **§5 Phase C — Stripe account** (can proceed in parallel with §4)
4. **§6 Phase D — GitHub org** (parallel)
5. **§9 Phase G — Server entitlements** (pure code, can start any
   time after §5 — just needs the webhook secret + Stripe keys)
6. **§7 Phase E — Landing page** (needs the Stripe price IDs from
   §5 + the GitHub repo from §6)
7. **§8 Phase F — Email routing** (needs domain from §4)
8. **§10 Phase H — Final consolidation + runbook + Sentinel**

Ralph's loop can re-order opportunistically; the gates are:
- Don't start §4–§6 until §3 Gmail is verified working
- Don't start §7 deploy until §6 repo exists + §4 domain is on
  Cloudflare (else use `pages.dev` URL)
- Don't start §10 until everything else is done OR explicitly
  blocked on a human-needed step

---

## §13 — Done definition (Ralph's exit gate)

- [ ] §3 Gmail created, can sign in via browser, recovery email set
- [ ] §4 Cloudflare account created (domain registered OR clearly
      blocked with `human-needed` flag)
- [ ] §5 Stripe account created, Product + 2 Prices configured,
      webhook endpoint registered, test-mode keys captured
- [ ] §6 GitHub org `pockethands` exists, `landing` repo created
- [ ] §7 Landing page repo built locally (`npm run build` passes),
      deployed to Cloudflare Pages (`pages.dev` URL responds 200),
      Stripe Checkout function tested with test card
- [ ] §8 Email routing configured (or `human-needed` flag if §4
      blocked)
- [ ] §9 All `.pockethands-patches/v0/openhands/server/billing/`
      files exist, `pytest tests/billing/ -v` passes 100%, `mypy`
      clean, `ruff check` clean
- [ ] §10 Final credentials file exists at
      `~/.config/openhandapp/business-credentials.json` (mode 0600),
      staging file deleted, runbook written
- [ ] Sentinel reviewed every phase + a final whole-PRD review;
      all critical/high findings either fixed or dismissed with
      reason in `sentinel_record_feedback`
- [ ] This PRD updated with §15 implementation-notes appendix

---

## §14 — Hard "do NOT do this" list

- Do NOT use Joseph's existing personal Chrome (Pattern A from
  agent-browser skill). Always Pattern B with the dedicated profile.
- Do NOT enter any credit card numbers anywhere.
- Do NOT enable SMS 2FA on any account.
- Do NOT commit `~/.config/openhandapp/*` to git.
- Do NOT echo passwords, recovery codes, API keys, or webhook
  secrets to chat, journal, MemPalace, Sentinel context, or any
  committed file.
- Do NOT sign up to extra services this PRD doesn't list (Slack
  notifications, Discord webhooks, Notion integration, etc.).
- Do NOT flip Stripe to live mode. Test mode only.
- Do NOT touch the existing OpenHands `:e3d9abf-patches-vN` image —
  the entitlements work lands in a new patches-vN+1 image that
  Joseph rebuilds on WSL manually (per AGENTS.md rule 1, Ralph never
  touches WSL).
- Do NOT push the landing repo from inside OpenHandApp — keep them
  separate. Landing repo is its own working dir
  `/Users/bigsms/src/Projects/pockethands-landing/`.
- Do NOT open `OPENHANDS_ALLOWED_GITHUB_LOGINS` further (it's
  already open per Joseph's 2026-05-21 lockdown change).

---

## §15 — Implementation notes (Ralph appends)

(Initially empty.)

---

## §16 — Pre-answered FAQs

| Q | Default |
|---|---|
| What if Gmail demands phone verification? | STOP, ask Joseph for a number. He enters it himself; Ralph never sees it. |
| What if the chosen domain is taken on Cloudflare? | Try the §4.2 fallbacks in order. If ALL taken, STOP and ask Joseph. |
| What if Stripe demands ID verification (passport upload)? | STOP and ask Joseph. He uploads his ID via the dashboard himself. |
| What name does Stripe see? | "Joseph Lewis" (real legal name, AML requirement). The PUBLIC-FACING brand is "PocketHands" (set via Statement Descriptor + Public Business Name in Stripe settings). |
| Where does the Stripe account get tax registered? | New Zealand. GST registration is below the threshold for v1; Joseph handles this when revenue requires. |
| Should we set up Plausible / Posthog / analytics on the landing page? | NO. Privacy-first launch. Cloudflare's free analytics is enough for v1. |
| Should we set up a status page / uptime monitor? | NO. Out of scope. |
| Should we offer free trials? | NO for v1 — Stripe Checkout supports it but adds complexity. Add later. |
| What currency? | USD (largest addressable market). Stripe handles NZD payouts. |
| Promotion codes? | YES (set `allow_promotion_codes: true` in §7.4) — Joseph creates a launch promo "EARLYBIRD-50OFF" manually from Stripe dashboard later. |
| GDPR cookie banner? | NO (Cloudflare's edge handles essentials only; we collect no third-party tracking). The privacy policy explains this. |

---

## §17 — Why this PRD exists

PocketHands has a working multi-user server, an empirically-proven
isolation model, an FCM push pipeline, and a sibling pair of PRDs
(server + Flutter UI) that ship the community MCP catalog. The
LAST missing piece for taking money is the commercial scaffolding —
a business identity, a way for users to pay, a way for "they paid"
to turn into "they can submit". This PRD ships that scaffolding.

When this PRD merges + Joseph completes the manual gates in §10.2,
PocketHands is taking real revenue.

**End of PRD.**
