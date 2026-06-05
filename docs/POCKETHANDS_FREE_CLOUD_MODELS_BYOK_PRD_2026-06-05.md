---
tags: [project-doc, openhandapp, gocode, llm, providers, byok, free-models, onboarding, prd]
date: 2026-06-05
status: planned
issue: "GoCode — Free cloud-model providers (BYO-key) + kill the mandatory LLM setup screen"
builds_on: "Existing LLM Profiles overhaul (LlmProvider enum + kBuiltInProviders + BYOK flow in lib/features/settings/llm_profiles/*) and the 4-step onboarding wizard."
relates_to: "POCKETHANDS_OFFLINE_ASK_LOCAL_MODEL_PRD_2026-06-05.md (the on-device model is the TRUE zero-key/zero-setup path; this PRD is the cloud-key side)."
---

# PocketHands — Free Cloud Models (BYO-Key) + No-Mandatory-Setup PRD

> **One-line pitch.** Make GoCode usable without the user owning an expensive
> frontier API key: add the popular **free cloud providers** (Groq, Google AI
> Studio/Gemini, OpenRouter free router, Cerebras, NVIDIA NIM, OpenCode Zen) to
> the existing provider picker — **BYO-key at the top** — each with a **"get a
> free key in ~60 s" wizard**, plus any **OpenAI-compatible HTTP endpoint** (incl.
> local-network). Result: the LLM step stops being a blank wall and the app feels
> "works out of the box," while **you (the operator) never pay a cent.**
>
> **Author convention.** Mirrors the offline-cache / offline-ask sub-PRDs: ordered,
> independently-shippable tasks (T-F1 … T-Fn), each with a verify step + commit.
> Human-or-Ralph executable. **User does manual/ADB testing after ship; Ralph
> writes + runs unit/widget tests per task.**

---

## 0. The legal/business reality (DECISION — read before anything)

The user asked: *"Can I ship free models (Groq/Gemini/Cerebras/NIM) baked in with
MY key, still make money, and not get sued by OpenCode/OpenRouter?"* Researched
2026-06-05. **The answer drives the whole design:**

| Path | Free to operator? | Legal? | Works at public scale? | Verdict |
|---|---|---|---|---|
| **Embed OPERATOR's key for all users** (sponsored) | ❌ You pay / you hit caps | ❌ Groq: "you cannot resell the API"; OpenRouter: reselling prohibited; Gemini free = trains on prompts + human review | ❌ Limits are **org-level** (e.g. Groq ~14.4k req/day **shared across your ENTIRE userbase**) → instant 429 storm at launch | ❌ **REJECTED** — breaks the "I never pay" rule AND the ToS AND scaling |
| **BYO-key per user** (user pastes their own free key) | ✅ You pay $0, forever | ✅ You're a client, not a reseller — 100% allowed | ✅ Each user has their OWN quota → no shared-cap collapse | ✅ **CHOSEN** |
| **Become a paid partner/reseller** | ❌ You pay + absorb abuse | ✅ (with a contract) | ✅ | 🔶 Future, only if you ever want a paid managed tier |

**Why "embed my key" is a trap (the part the user must internalise):** free-tier
rate limits are enforced **per organization/account, not per end-user**. One
sponsored key = one shared bucket for *everyone* who installs GoCode. The day you
market it publicly and people hammer it, all users share ~14k requests/day and the
free tier **dies for everyone at once** — and you'd be tempted to pay to lift the
cap (violates the strict no-pay rule) or you'd be reselling (violates ToS). So the
sponsored-key idea is rejected on all three axes: cost, legality, scalability.

**The chosen model — BYO-key per user — gives ~95% of the dream for $0:**
- The operator pays **nothing, ever** (hard rule satisfied permanently).
- Each user uses **their own** free Groq/Gemini/OpenRouter quota → public launch
  scales linearly with users, never collapses.
- You keep **full freedom to monetise the GoCode app/features** — charging for the
  app is legally unrelated to which LLM key a user pastes in. No vendor can touch
  you because you never touch their billing.

**The TRUE "zero key, zero setup, fully free" path is the on-device local model**
(separate queued PRD). That one needs no key at all and runs on the user's phone.
This PRD is the **cloud** complement: low-effort, high-appeal, zero-operator-cost.

> **Operator guidance surfaced in-app:** a short, honest note that free cloud tiers
> rotate / rate-limit / (for Gemini free) may train on prompts, so the user chooses
> with eyes open. This is also our legal cover — we never present a free key as
> "ours."

---

## 1. Problem statement (verbatim user intent, distilled)

1. **BYO-key for ANY/ALL providers** — Groq, Gemini, OpenRouter, Cerebras, NVIDIA
   NIM, OpenCode Zen — **plus** plain **OpenAI-compatible HTTP endpoints**
   (local-network/self-hosted). BYO-key should be **at the top** of the selection.
2. **Remove the mandatory "add your LLM" gate** at signup/login. It's redundant —
   especially once the on-device model exists. Make the app usable immediately.
3. **"Works out of the box"** feel: a fresh install shouldn't hit a blank LLM wall.
4. **Operator pays nothing** — strict rule. No sponsored key that the operator
   funds. (Confirmed in §0: BYO-key achieves this.)
5. **Rotation / fallback** across free models when one 429s (user's instinct —
   correct, it's the standard pattern).
6. **Autopilot/Sentinel defaults**: leave the user's saved defaults intact; only
   fill a sensible default when none is set.

---

## 2. Current architecture — ground truth (audited 2026-06-05)

**Good news: most of the plumbing already exists.** This PRD is largely an
*extension* of the LLM Profiles overhaul, not a from-scratch build.

- **Provider picker already exists.** `lib/features/settings/llm_profiles/llm_provider.dart`
  defines `enum LlmProvider { anthropic, openai, google, openrouter, otherCompatible }`
  + `kBuiltInProviders` (a `List<LlmProviderTemplate>`), each with `displayName`,
  `defaultBaseUrl`, `keyHelpUrl` (deep-link to the vendor's key page), `icon`,
  `description`. The BYOK flow routes `/settings/profiles/new/byok/<providerId>`.
- **Server contract is provider-agnostic.** The server only ever receives the
  `{ model, base_url, api_key }` triple (`profiles_service.dart` →
  `POST /api/v1/settings/profiles/{name}` with body `{ "llm": { model, base_url,
  api_key } }`). Adding a provider is therefore **a Flutter-only template + a base
  URL + a model list** — NO server change needed (this is the key leverage point).
- **Base URL is required but no longer hard-pre-filled** for `otherCompatible`
  (deliberate, per 2026-05-27 user direction — `llm_profiles_screen.dart:1886`).
  Many OpenAI-compatible endpoints differ; we pre-fill for *known* providers only.
- **Key is optional at the profile level** — create-mode blank key sends no key
  (some compatible endpoints need none) (`profiles_service.dart:427`). So a
  local-network endpoint with no auth already works.
- **Model discovery exists** — `model_discovery_service.dart` +
  `provider_select_models_screen.dart` already fetch a provider's model list.
- **Onboarding LLM step is ALREADY optional/skippable.**
  `onboarding/steps/default_model_step.dart`: brand-new users see "Adding a model
  is optional — skip and just use phone alerts," with a "Skip for now" affordance;
  `finishOnboarding()` flips the completion flag and the router
  (`_AuthRouterListenable`) redirects to Home **without** requiring a profile. So
  the "mandatory page" is *already not strictly mandatory* — the real fix is making
  the path **valuable & guided** (free options + a key wizard) and making sure
  zero-config users land somewhere useful (the on-device model / a clear nudge),
  not deleting a screen that's already skippable.

### Hard constraints (must hold for every task)
- **No server changes.** Everything flows through the existing `{model, base_url,
  api_key}` contract + the existing profiles endpoints. If a task seems to need a
  server change, STOP and raise it — it almost certainly doesn't.
- **Operator never funds inference.** No bundled operator key. BYO-key only. (A
  future managed/paid tier is a separate PRD with a real vendor contract.)
- **Per-user isolation.** Keys live where they live today (server-side per-user
  profile storage / secure storage) — never shared across accounts, never logged.
- **Don't regress saved defaults.** Autopilot/Sentinel/active-profile selections
  the user already set are untouched; we only fill defaults when none exist.
- **Build safety every task** (iOS + Android, debug + release; `flutter analyze`
  clean). These are mostly Dart/UI changes, so low native risk — but still gated.
- **Honesty about free tiers.** Surface rotation/rate-limit/training caveats; never
  imply a free key is operator-provided or unlimited.

---

## 3. Goals & non-goals

### Goals (this PRD)
- **G1.** Add free/aggregator providers to `kBuiltInProviders`: **Groq**,
  **Cerebras**, **NVIDIA NIM**, **OpenCode Zen**, and keep **Google Gemini** +
  **OpenRouter** (already present) — each with correct `defaultBaseUrl` +
  `keyHelpUrl` + a curated default model. All are OpenAI-compatible endpoints.
- **G2.** **BYO-key at the TOP** of the provider picker + a clear visual grouping:
  "Bring your own key (free options available)" first, then frontier (Anthropic/
  OpenAI), then "Any OpenAI-compatible / local-network endpoint."
- **G3.** A **"Get a free key in ~60s" wizard** per free provider: a short
  explainer + a one-tap deep-link to the vendor's key page (`keyHelpUrl`) + a paste
  field + validate. Lowers the BYO-key barrier to near-zero.
- **G4.** **No blank LLM wall on fresh install**: the onboarding LLM step is
  reframed around the free options + the on-device model, and the app is fully
  usable immediately (already skippable; make the skip path land somewhere useful).
- **G5.** **OpenAI-compatible HTTP endpoint** (incl. `http://` local-network) is a
  first-class, clearly-surfaced option (already supported; surface it better +
  allow plain-HTTP for LAN with an explicit "insecure, local only" acknowledgement).
- **G6.** **Free-tier honesty**: per-provider caveat copy (rotation, rate-limits,
  Gemini-free-trains-on-prompts) shown at selection time.
- **G7.** (Stretch) **Fallback rotation**: when the active profile 429s, optionally
  fall back to another configured free profile (user opt-in), oldest-tried-first.

### Non-goals (explicitly OUT — separate future work)
- **N1.** **Operator-sponsored / bundled key** (rejected in §0 — cost + ToS + scale).
- **N2.** **Reselling / a managed paid tier** (future, needs a vendor contract).
- **N3.** **Auto-account-creation** with a vendor on the user's behalf (OAuth into
  Groq/Google etc.) — the fast path is the **"get a free key in ~60s" wizard**
  (deep-link → create key → paste → auto-discover models), which IS the sub-60-second
  flow. **Note:** OpenCode Zen has **no OAuth** (verified — their docs + open request
  #8526), so there is no "Sign in with OpenCode" button to build. The only genuine
  no-key OAuth providers are **GitHub Copilot + OpenAI** (device-code) — covered as the
  **stretch T-F8**, not a v1 requirement.
- **N4.** **Server-side multi-key rotation / pooling** — fallback (G7) is a
  client-side, user-opt-in convenience, not a server key pool.
- **N5.** Changing the **server `{model, base_url, api_key}` contract**.
- **N6.** Provider-specific non-OpenAI request shapes (Anthropic-native, Gemini
  `generativelanguage` native) — we only add providers reachable via their
  **OpenAI-compatible** endpoints to avoid server work (Groq/Cerebras/NIM/Zen/
  OpenRouter are all OpenAI-compatible; Gemini already templated).

---

## 4. Provider catalog (the new templates)

All entries below are OpenAI-compatible `/chat/completions` endpoints → they slot
into `kBuiltInProviders` with no server change. **Verify base URLs + default model
ids at implementation time** (vendors change these; the table is a starting point).

| Provider | `defaultBaseUrl` (verify) | `keyHelpUrl` | Free tier note | Tool-calling |
|---|---|---|---|---|
| **Groq** | `https://api.groq.com/openai/v1` | `https://console.groq.com/keys` | Free, no card; **org-level** caps (~30 RPM, ~14.4k RPD/model); commercial OK; **no reselling** (so BYO-key only) | ✅ (Llama/Qwen/gpt-oss) |
| **OpenRouter** *(present)* | `https://openrouter.ai/api/v1` | `https://openrouter.ai/keys` | `:free` variants + `openrouter/free` router; ~200 RPD unfunded / ~1000 with ≥$10; **no reselling** | ✅ (router filters for tool-capable) |
| **Google Gemini** *(present)* | `https://generativelanguage.googleapis.com` | `https://aistudio.google.com/apikey` | Free quota; **trains on prompts + human review on free tier** → surface a clear privacy caveat | ✅ |
| **Cerebras** | `https://api.cerebras.ai/v1` | `https://cloud.cerebras.ai/` (keys) | Free dev tier; fast; per-account limits | ✅ (Llama/Qwen) |
| **NVIDIA NIM** | `https://integrate.api.nvidia.com/v1` | `https://build.nvidia.com/` | Free credits/trial; hosts Kimi/DeepSeek/Qwen | ✅ |
| **OpenCode Zen** | `https://opencode.ai/zen/v1` | `https://opencode.ai/` (Zen) | Rotating **free** models (DeepSeek-V4-Flash-Free, MiMo, Nemotron, Big Pickle) for feedback; roster changes | ✅ |

> **Curated default model per provider.** Each template carries a sensible default
> model id (a tool-capable, free-tier-eligible model) so the "60s wizard" can
> pre-select one and the user can change it via the existing model-discovery
> screen. Keep the default-model id in the template **data**, easy to update.

> **Per-provider caveat copy** (G6): short, honest one-liners shown on the tile
> and/or the credentials screen — e.g. Groq "free, but shared org rate limits",
> Gemini-free "Google may use your prompts to improve their models", Zen "free
> models rotate and may disappear". This is both UX and legal cover.

---

## 5. Task breakdown (ordered, each independently shippable)

> Ordering: data/templates first (lowest risk), then picker reordering + grouping,
> then the key wizard, then onboarding reframe, then LAN-endpoint polish, then the
> optional fallback. **Build + tests green after every task. Commit after each.**
> No server changes in ANY task.

### T-F1 — Add the new provider templates (data only)
- Extend `LlmProvider` enum + `kBuiltInProviders` with **Groq, Cerebras, NVIDIA
  NIM, OpenCode Zen** (Gemini + OpenRouter already exist). Each gets
  `defaultBaseUrl`, `keyHelpUrl`, `icon`, `description`, a `freeTier` flag, a
  `caveat` string (§4), and a `defaultModelId`.
- Add `fromRouteId`/`routeId` cases so the BYOK route resolves for each.
- **Verify:** unit tests: every provider round-trips `routeId ↔ fromRouteId`; every
  template has a non-empty base URL + key-help URL (except `otherCompatible`);
  `freeTier` providers carry a non-empty `caveat`. `flutter analyze` clean.

### T-F2 — Provider picker: ordering + grouping (BYO-key at top)
- Reorder/group the picker into three labelled sections, in order:
  1. **"Bring your own key — free options available"** → Groq, OpenRouter, Gemini,
     Cerebras, NVIDIA NIM, OpenCode Zen (free-tier badge on each).
  2. **"Premium frontier (your key)"** → Anthropic, OpenAI.
  3. **"Any OpenAI-compatible / local endpoint"** → otherCompatible.
- Add a small "Free" badge + the one-line caveat under each free provider.
- **Verify:** widget test asserts section order (BYO/free group first), the free
  badge renders on free providers, and tapping a tile routes to its BYOK screen.

### T-F3 — "Get a free key in ~60s" wizard
- On the credentials screen for a `freeTier` provider, add a compact wizard:
  step explainer → **"Open <provider> to get a free key"** button (launches
  `keyHelpUrl` via `url_launcher`) → paste field → **Validate** (a cheap
  `/models` or tiny `/chat/completions` probe through the existing discovery/save
  path) → save profile with the curated `defaultModelId` pre-filled.
- Show the provider's caveat inline. Pre-fill `base_url` from the template.
- **Verify:** widget tests for the wizard states (explainer / launching / paste /
  validating / success / error). Unit test: save uses template base URL + default
  model + typed key; blank key on a key-required provider is rejected with a clear
  message; validation failure surfaces a friendly error.

### T-F4 — Onboarding reframe: the explicit 3-choice LLM step (no blank wall)
- Rework `default_model_step.dart` into a clear **three-choice** surface (the user's
  desired sign-up flow), framed positively:
  1. **⚡ Quick free setup** → opens the grouped free-provider picker + the "get a free
     key in ~60s" wizard (T-F3). If the on-device-model PRD has shipped, list
     **"Use a free on-device model (no key needed)"** as the FIRST sub-option here.
  2. **🔑 Use your own key / endpoint** → the BYO-key picker (any provider) **and**
     the OpenAI-compatible / LAN endpoint path (T-F5). Covers Anthropic, OpenAI, and
     any `base_url`.
  3. **Skip for now** → lands on Home with a dismissible nudge (keeps it skippable —
     it already is).
- Keep the step non-mandatory (router never hard-gates on a profile). The THREE
  choices must be visually distinct and one-tap each.
- **Verify:** widget tests: brand-new user sees the THREE choices; "Quick free" opens
  the free picker/wizard; "Use your own key" opens the BYO/endpoint path; "Skip" lands
  on Home with the nudge; brand-new user sees the free-first framing + working
  skip; returning user with profiles sees the confirmation path (unchanged). No
  change to `auth_controller.dart` / router gating (still never hard-gates on a
  profile).

### T-F5 — OpenAI-compatible / local-network endpoint polish
- Make `otherCompatible` clearly support **local-network** endpoints: allow an
  explicit `http://` base URL with an **"insecure — local network only"**
  acknowledgement checkbox (keep `https://` the default/expected). Helper text:
  "Point at Ollama / LM Studio / vLLM / a LAN LiteLLM proxy." Key optional.
- **Verify:** unit tests: `http://` LAN URL accepted only with the ack flag; key
  optional; the saved triple is `{model, base_url(http), api_key?:null}`. Widget
  test for the ack-gated http path.

### T-F7 — Auto model-discovery for EVERY provider (incl. API-key ones)
- Ensure the existing `model_discovery_service` + `provider_select_models_screen` are
  wired for **ALL** providers in `kBuiltInProviders` — not just the free ones. After a
  key is saved (or a base_url for keyless LAN), the model picker **auto-fetches the
  live `/models` list** for that provider (Anthropic, OpenAI, Groq, Gemini, OpenRouter,
  Cerebras, NIM, Zen, otherCompatible). The curated `defaultModelId` is pre-selected,
  but the user can pick any discovered model. Where a provider lacks a usable `/models`
  endpoint, fall back to the template's curated list (no dead end).
- **Verify:** unit tests per provider class: with a mocked `/models` response the
  picker lists the returned ids; on `/models` failure it falls back to the curated
  list; the default model is pre-selected; a key-required provider with no key shows
  the curated list until a key is entered. Confirm discovery runs for **API-key**
  providers (Anthropic/OpenAI), not only free ones.

### T-F8 — (Stretch) device-code "Sign in with…" for providers that actually support it
- **Reality (verified 2026-06-05):** OpenCode **Zen has NO OAuth** (their own docs +
  open feature request "Zen OAuth login" #8526). The genuine no-key OAuth options are
  **GitHub Copilot** and **OpenAI ChatGPT** via **device-code flow**. So: for these two
  ONLY, offer a "Sign in with GitHub Copilot / OpenAI" button that runs the device-code
  flow (show user-code → they authorize in a browser → poll for the token → save as the
  provider credential). This is the closest legitimate "sign in, no key" path. **Do NOT
  fabricate an OpenCode-OAuth button — it does not exist.**
- This is a **stretch** (queued behind T-F1..T-F7): if it can't land cleanly in the
  task budget, mark it `[DEFERRED]` and ship the key-wizard as the headline free path.
- **Verify:** unit tests for the device-code state machine (request code → pending →
  authorized → token saved; denied/timeout handled). Gated so only Copilot/OpenAI show
  the OAuth button; all other providers keep the key/endpoint path.

### T-F6 — (Stretch) opt-in free-model fallback rotation
- Add an OPT-IN "Auto-fallback on rate limit" setting: maintain an ordered list of
  the user's configured free profiles; on a `429` from the active one, retry the
  request via the next free profile (oldest-tried-first), with backoff + a cap.
  Surface which model actually answered. Leave the user's saved active default as
  the *primary*; fallback never silently changes their default.
- **Verify:** unit tests for the rotation selector (429 → next, exhaustion → error,
  backoff/cap respected) and that a non-429 error does NOT rotate. Off by default;
  proven no behavioural change when disabled.

---

## 6. Hard guardrails (apply to EVERY task — for Ralph)

1. **NO OPERATOR-SPONSORED KEY, EVER.** Do not bundle, hardcode, or ship any
   operator-funded API key. BYO-key only. If a task tempts you toward a shared key,
   STOP — that's N1 (rejected on cost + ToS + scale grounds, §0).
2. **NO SERVER CHANGES.** Everything goes through the existing `{model, base_url,
   api_key}` profiles contract + existing endpoints. If a task *seems* to need a server
   change, you're doing it wrong: **do NOT stop and wait for a human** — re-scope the
   task to stay client-side (the contract already supports BYO endpoints), log a
   one-line `.ralph/tracker.md` note explaining what you avoided, and continue. If it
   truly cannot be done client-side, mark that task **deferred** in the tracker and move
   to the next task rather than blocking the loop.
3. **NEVER LOG OR LEAK KEYS.** API keys are secrets — never print, never put in
   cache, never include in analytics/Sentinel diffs. Same handling as today.
4. **DON'T REGRESS SAVED DEFAULTS.** Active profile, Autopilot/Sentinel default
   selections stay as the user set them; only fill a default when none exists.
5. **DON'T HARD-GATE ONBOARDING ON A PROFILE.** The LLM step stays skippable; the
   router must never require a profile to reach Home. Don't touch
   `auth_controller.dart` router gating.
6. **HONESTY COPY IS REQUIRED, NOT OPTIONAL.** Free-tier caveats (rotation,
   rate-limits, Gemini-free-trains-on-prompts) must be visible at selection. This
   is legal cover + user trust — treat missing caveat copy as an incomplete task.
7. **BUILD SAFETY EVERY TASK.** iOS+Android, debug+release, `flutter analyze`
   clean. Mostly Dart/UI — but still gated. ONE task = ONE commit.
8. **USER DOES MANUAL/ADB TESTING.** Ralph writes/runs unit+widget tests; don't
   block on a device. Real-key validation against live vendors is the user's job.
9. **VERIFY VENDOR URLs/MODELS AT IMPLEMENTATION TIME.** The §4 table is a starting
   point; base URLs + default model ids drift. Confirm before baking into a template
   (a quick web check or a `/models` probe).

---

## 7. Risks & mitigations

| Risk | Mitigation |
|---|---|
| Operator tempted to ship a sponsored key | §0 + guardrail 1 reject it explicitly on cost/ToS/scale; the on-device model PRD is the real zero-key path |
| Free vendor changes base URL / model roster | Templates are swappable data; verify-at-implementation guardrail; `otherCompatible` is always a fallback |
| Gemini-free trains on user code | Explicit privacy caveat at selection; recommend paid/BYO-paid or on-device for sensitive code |
| Free tiers 429 under the user's own load | Per-user quota (not shared) already softens it; opt-in fallback rotation (T-F6); clear "rate-limited, try another free model" UX |
| User pastes a bad/empty key | Validation probe in the wizard surfaces a friendly error before save |
| LAN `http://` endpoint = insecure | Explicit "insecure, local-network only" ack checkbox gates plain-http |
| Scope creep into server-side key pooling | N4 + guardrail 2 keep it client-side, user-opt-in |
| Marketing implies "free unlimited AI" | Honesty copy (G6) + "free options (your key)" framing avoids the over-promise |

---

## 8. Testing strategy
- **Unit + widget only** (Ralph). Live-vendor key validation + real 429 behaviour
  is the **user's** manual job after ship.
- **No-secret tests**: assert keys never appear in logs/serialized diagnostics.
- **No-server-change invariant**: assert the saved payload is exactly the existing
  `{model, base_url, api_key?}` triple for every new provider.
- **Onboarding-not-gated test**: a user who skips the LLM step still reaches Home.
- **Default-preservation test**: adding a free profile does not change an existing
  active/Autopilot/Sentinel selection.

---

## 9. Definition of done
- [ ] Picker shows **BYO-key (free options) at the top**, grouped, with Free badges
      + honest caveat copy; Groq/Cerebras/NVIDIA-NIM/OpenCode-Zen added alongside
      the existing Gemini/OpenRouter; Anthropic/OpenAI grouped as premium; any
      OpenAI-compatible/local endpoint clearly available.
- [ ] A "get a free key in ~60s" wizard per free provider: deep-link → paste →
      validate → save with a sensible default model pre-filled.
- [ ] OpenAI-compatible **local-network `http://`** endpoint supported behind an
      explicit insecure-ack; key optional.
- [ ] Fresh install has **no blank LLM wall** — free options + on-device-model
      framing; the step stays skippable; skip lands on Home with a useful nudge.
- [ ] **Zero operator-funded keys** anywhere in the codebase.
- [ ] **No server changes**; saved payload is the existing `{model, base_url,
      api_key}` triple; keys never logged.
- [ ] Saved defaults (active/Autopilot/Sentinel) are preserved.
- [ ] (If shipped) opt-in fallback rotation works and is off by default.
- [ ] `flutter analyze` clean; unit/widget tests green; Sentinel pass; iOS+Android
      builds (debug+release) succeed.

---

## 10. Out-of-PRD follow-ups (parking lot)
- **Managed/paid GoCode tier** (operator-provided keys via a real vendor reseller/
  enterprise contract) — distinct business + PRD (N1/N2).
- **In-app vendor signup** (OAuth into Groq/Google to mint a key without leaving
  the app) (N3).
- **Server-side key pooling / smart routing** (N4).
- **Native (non-OpenAI) request shapes** for Anthropic/Gemini if ever needed (N6).
- **Marketing/feature-catalog doc** — capture the "free to run, BYO-key or on-device,
  not reliant on a paid LLM" differentiator (cross-refs the on-device PRD).
