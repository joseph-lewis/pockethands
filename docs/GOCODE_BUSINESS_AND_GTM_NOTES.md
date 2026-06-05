---
tags: [project-doc, openhandapp, gocode, business, pricing, gtm, marketing, capacity, infra, strategy]
date: 2026-06-05
status: living-strategy
purpose: "Business + go-to-market home: pricing model, capacity/server sizing, cost-per-user, and the free-funnel marketing playbook. NOT a feature doc (features live in GOCODE_FEATURE_CATALOG.md). Captures the operator's own notes + verified facts; decisions still TBD where marked."
---

# GoCode — Business & Go-To-Market Notes

> **Why this doc exists.** The feature catalog answers "what does it do?". This doc
> answers "how do we make money, what does it cost us to run, what server do we
> need, and how do we get users — for free?". Several numbers here are **draft
> proposals from the operator's notes**, not final decisions; they're marked.
> Cross-checked against the live infra audit where possible.

---

## 1. Pricing model — "Storage-tiered flat with hibernation enforcement" (DRAFT)

The guiding constraints (operator's hard rules):
- **Never pay for the user's LLM** — BYO-key (or free cloud / on-device). Tier
  benefits are about **our infrastructure** (storage, warm containers, concurrency,
  priority), never about LLM tokens.
- **No per-action metering** — one predictable monthly charge; the only "usage"
  knob is a single visible **storage bar**.
- **Idle users must cost ~$0** — hibernation + retention caps make a dormant Free
  user effectively free to host.
- **We must make money at the end of the day.**

### Proposed tiers (DRAFT — numbers not final)

| Tier | Price | Caps that protect us | Rationale |
|---|---|---|---|
| **Free** | $0 | 1 GB total storage (chats + MemPalace + Obsidian + Sentinel state); all trusted MCPs but containers **hibernate after 10 min idle**; 30-day rolling history; **1 active Autopilot loop**; no private user MCPs | Try-before-buy; a dormant Free user costs ~$0.10/mo |
| **Pro** | $9/mo or $90/yr | 10 GB storage; 30-min idle-before-hibernate; unlimited history; **3 concurrent loops**; user-private MCPs (run in their sandbox, ~no extra cost); email support | The sweet spot; under $10 psychological floor |
| **Power** | $25/mo or $240/yr | 100 GB storage; **always-warm** containers; **10 concurrent loops**; priority queue; optional self-host bundle; priority support | For daily-dependent users who justify 24/7 compute |
| **Team / Enterprise** | "Contact us" | Custom (≈ $X/seat + dedicated VM) | Don't price yet — wait for first inbound |

### Why these numbers (operator reasoning, retained)
- **$9 Pro is deliberately < $10** — undercuts Cursor/Claude Pro/Continue (~$20).
  Positions GoCode as the **mobile companion**, not an IDE replacement.
- **$25 Power is 2.8× Pro, not 10×** — our cost delta is storage + always-warm
  containers, roughly proportional (we're not hosting Opus inference).
- **Annual ≈ 17% off** — standard; smooths cash flow, cuts churn.
- **No overages exist** — users either fit the tier or upgrade; nothing to cancel
  before paying.

### The three protections that make a free tier survivable
1. **Hard storage caps + auto-archive** — at the cap, oldest convos compress to
   read-only (re-hydrate in seconds); soft warning at 80%.
2. **Real hibernation** — already partially built (`mcp_catalog/hibernation.py`,
   ~563 LOC); tune thresholds per tier. **This is the secret weapon** — idle Free
   users cost ~nothing.
3. **Per-tier concurrent-loop cap** — a tier check before allowing a new Autopilot
   loop; fits the existing supervisor.

> **Legacy/founder pricing (TODO decide):** a "first 100 customers" lifetime rate is
> on the table — but only set it once the per-user cost math (below) confirms the
> margin. Don't promise a legacy price that loses money at scale.

---

## 2. Capacity & server sizing — the honest math

> **The critical distinction:** "N users" ≠ "N concurrent active sandboxes." Cost
> and crash-risk are driven by **concurrency**, not total signups. The idle reaper
> aggressively stops dormant containers, so 100 signups with ~5 active at once is
> fine; 100 *concurrently active* is not.

### Current box — can it hold 100 users? (audited, honest answer: not safely)
- **RAM is the hard ceiling.** WSL has ~30 GiB total, **shared** with other Docker
  stacks on the box (other projects' dev/Supabase stacks already eat ~5 GiB).
  OpenHands does not own the machine.
- **Each active user = their own sandbox container** (~0.5–1.5 GiB RAM once the
  agent is working; image ~5.2 GB on disk).
- **Risk: no per-sandbox memory cap is set today** — one heavy build can balloon
  unbounded. **Fix before scaling: set `--memory` per sandbox.**

| Concurrent ACTIVE users | Rough RAM | Outcome on this 30 GiB shared box |
|---|---|---|
| ~6–8 | ~6–12 GiB | ✅ Fine |
| ~12–15 | ~15–25 GiB | ⚠️ Tight / risky with other stacks |
| ~20+ | >30 GiB | ❌ OOM-killer fires |
| 100 concurrent active | way over | ❌ Hard crash |

> Mitigation already live: idle reaper (TTL ~120s, sweep ~30s) cleans idle
> containers fast — so total signups scale further than concurrency suggests.

### What to buy for 100 → 1000 DAU (sizing guidance)
Assumptions: ~10–15% of DAU are *concurrently active* at peak; ~1 GiB RAM/active
sandbox with a hard cap; CPU-bound (no GPU needed — inference is BYO-cloud/LLM,
NOT on our server).

| Target | Peak concurrent active (≈12%) | RAM (1 GiB/sandbox + ~8 GiB OS/services) | vCPU (≈0.5–1/active + headroom) | Disk (5–10 GB image + per-user storage) |
|---|---|---|---|---|
| **100 DAU (start)** | ~12 | **32–48 GiB** | 8–16 vCPU | 250–500 GB NVMe |
| **1000 DAU (jump)** | ~120 | **192–256 GiB** | 48–64 vCPU | 1–2 TB NVMe |

- **GPU: not required.** We do **not** run model inference on our server (BYO cloud
  key, or on-device). A GPU would only matter if we later self-host an LLM —
  separate decision. Budget CPU+RAM, not GPU.
- **Per-user memory cap is mandatory before 100 DAU** — otherwise one user OOMs
  everyone. This is the single most important infra fix.
- **Storage** scales with the tier caps (1/10/100 GB). Enforce caps + auto-archive
  or storage becomes the runaway cost.
- **Don't co-host** GoCode with unrelated Docker stacks at scale — give it a
  dedicated box/VM so capacity math is predictable.

### Cost factors to track per user (so subscription > cost)
RAM-minutes, storage GB, MCP containers, egress/traffic. **Efficiency levers that
don't sacrifice security:** (a) hard per-sandbox `--memory`/`--cpus` caps; (b)
hibernation thresholds per tier; (c) warm-pool sizing (don't keep more warm than
peak concurrency needs); (d) image slimming (5.2 GB is large — trim layers). These
keep isolation intact (still one container per user) while cutting idle waste.

---

## 3. Payments — Stripe-only at launch (recommendation)

**Recommendation: Stripe web checkout, NOT App Store IAP, at launch.**

| Factor | Stripe (web) | App Store IAP |
|---|---|---|
| Platform cut | 0% | 15–30% ($9 → $6.30–7.65) |
| Refunds / visibility | You control | Apple controls / opaque |
| Implementation | ~80% done (overlay billing code) | ~2 weeks (RevenueCat/StoreKit + Play Billing) |
| Mobile friction | Open web → checkout → return | One tap |

- **The Apple/Google linking rule (2026):** you may sell subscriptions on your
  website (e.g. `pockethands.app/pricing` / `gocode.app`) and **mention** pricing
  in-app, but **must not deep-link to checkout from inside the app.** Flow: user
  subscribes on the website → downloads app → signs in with GitHub OAuth. Same as
  1Password / prosumer SaaS. Safe.
- **Add IAP later only if** analytics (2–3 months post-launch) show the "go to
  website" step measurably hurts conversion. Then add IAP at a higher iOS price
  (e.g. $12.99) to absorb Apple's cut; keep web at $9.

---

## 4. The free-funnel marketing playbook — `@trygocode/notify`

**You've accidentally built a textbook funnel product.** The logic:

```
Free tool solves a real pain  →  Dev installs it  →
Tool tells them about the GoCode app  →  Dev downloads GoCode  →  Pays
```

### Why notify is uniquely positioned
- It solves a **universal** pain: *"I walk away and don't know when my agent is
  done."* Felt by every Cursor/Claude Code/OpenCode user running anything > 30s.
- The install is a **one-liner**: `npx @trygocode/notify@latest setup`. Competitors
  (Bark, ntfy) make you self-host a server.
- It's **genuinely unique today**: nothing else hooks Cursor's `stop` + Claude's
  `Stop`/`Notification` + OpenCode + wraps Autopilot/Homer loop completions in one
  clean package.
- **Hook mechanics (verified):** the notify hook is a harmless fire-and-forget
  exit-0 `Stop` hook (Claude `Stop` ↔ Cursor `stop` map 1:1), so it **coexists with
  anyone's loop-continuation hooks** (those return `decision:"block"`/exit-2 to keep
  the agent working — different purpose). The CLI also writes a suggested rules/skill
  file so setup is near-zero-manual. We deliberately **dropped `SubagentStop`** (too
  noisy — fires per subagent).

### Distribution channels (all free, developer-native)
Your audience is on **X, Reddit, Discord, Hacker News, GitHub** — **not** Facebook.
1. **Inside other tools' docs/changelogs/Discords** — the holy grail (10k downloads
   overnight); earn it by being good.
2. **Reddit** — r/cursor, r/ClaudeAI, r/LocalLLaMA; "I built X that does Y + demo GIF".
3. **X/Twitter** — share the one-liner; tag @cursor_ai / @AnthropicAI.
4. **Hacker News** — "Show HN: Free CLI that pings your phone when your AI coding
   agent finishes" — front page = hundreds of stars / thousands of downloads.
5. **GitHub search/trending** — good README + topics = organic discovery.

### GitHub setup (do this)
- **Separate public repo** (e.g. `github.com/gocode-notify/gocode-notify`) — clean
  star count, dedicated issues, README-as-landing-page. Copy `tools/gocode-notify/`
  in as the root (don't publish from the monorepo).
- **README = sales page**: a **2-sec phone-notification GIF** (QuickTime + Gifski),
  a "Why?" pain section, badges (npm/MIT/Node≥18), a "Works with: Cursor, Claude
  Code, OpenCode, Autopilot, Homer" row.
- **GitHub releases + CHANGELOG** per npm publish (keeps the project visibly alive).
- **Issues ON**, reply within 24–48h (the #1 factor in stars/recommendations).
- **Topics (free SEO):** `cursor mcp claude-code notifications push-notifications
  hooks cursor-ide ai-coding`.

### npm publish mechanics
1. npm account → create the **`@gocode`** (or keep `@trygocode`) org scope (free for
   public). 2. In `tools/gocode-notify/`: `npm publish --access public`. 3. Updates:
   bump semver in `package.json`, `npm publish` again; `@latest` users auto-pick-up.

### Sequenced campaign (after the app is live)
- **Week 1 — Foundations:** publish npm; create the polished public repo + GIF; get
  ~5 people to star (primes the algorithm).
- **Week 2 — Reddit:** one subreddit at a time, spaced out (no spam).
- **Week 3 — X thread:** problem → one-liner → phone screenshot → npm link; tag the
  vendors.
- **Week 4 — Show HN:** highest impact **with a live App Store link**.
- **Ongoing:** answer issues; update + post when Cursor/Claude ship new hook
  capabilities ("news hooks"); seed AI-coding YouTube comment sections.

### Sequencing vs. App Store
- **Now (pre-store):** finish the queued Ralph PRDs; publish npm + repo; post
  "beta/coming soon" to build early adopters (your most vocal advocates).
- **After store launch:** add the App Store link everywhere; do the **Show HN** then.

### Realistic outcome (operator's own estimate, retained)
500–2,000 GitHub stars + 10k–50k npm downloads in 3–6 months → a few hundred GoCode
app installs early; compounding, $0 ad spend.

### Cost: ~$0
npm publish, public repo, Reddit/X/HN posts — all free. Only optional cost: a
`~$12/yr` domain (e.g. `gocode-notify.dev`). Server already paid.

---

## 5. Open question — free-model "provider" business path

The operator asked: *"Do I need an enterprise/partner signup so a vendor manages my
key for my public app?"* Per the BYO-key PRD decision (§0 of
`POCKETHANDS_FREE_CLOUD_MODELS_BYOK_PRD_2026-06-05.md`):
- **For launch: NO signup needed.** Each user brings their own free key (Groq/
  Gemini/OpenRouter/etc.). Operator pays nothing; no reseller relationship; legal.
- **A managed/sponsored tier (operator-provided keys)** WOULD require a real vendor
  **partner/enterprise/reseller contract** (Groq/OpenRouter/etc. forbid casual
  reselling, and free limits are org-level so a shared key collapses at scale). That
  is a **future business decision**, not a launch dependency. Park it until there's
  demand + margin to justify absorbing inference cost + abuse risk.

---

## 6. Launch readiness — operational TODOs (not code)
From the commercialization checklist: trademark filing, company formation, EULA/ToS
+ privacy policy, Stripe bank-link + live-mode flip, App Store / Play submission,
landing page (`gocode.app`/`pockethands.app`). Code scaffolding (overlay billing,
entitlements) is ~partly built; these operational items gate the paid launch.

> **Maintenance:** this is a living strategy doc. Update pricing once the per-user
> cost math is validated on the new box; flip TODOs as they're done.
