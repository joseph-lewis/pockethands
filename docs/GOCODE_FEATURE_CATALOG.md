---
tags: [project-doc, openhandapp, gocode, feature-catalog, marketing, differentiators, positioning]
date: 2026-06-05
status: living
purpose: "Single source of truth for what GoCode DOES (shipped) + what's coming (planned/queued). Marketing-and-truth doc — every claim is grounded in code/docs, with an honest SHIPPED/PLANNED/QUEUED status."
---

# GoCode — Feature Catalog & Differentiators

> **What this doc is.** The one place that answers *"what does GoCode actually
> do, what's real today, what's coming, and what sets us apart?"* — for both
> marketing and engineering truth. Every feature carries an honest status badge.
> When you ship or queue something, **update this file** (it's a living doc).
>
> **Status legend:**
> - ✅ **SHIPPED** — code-complete and in the app. A *(deploy asterisk)* note means
>   the code is built but a server-side enable/config/release-gate step remains
>   (e.g. set an env var, deploy the overlay, configure OAuth) — noted inline.
> - 🟡 **PLANNED** — designed in a PRD or notes, not yet built.
> - 🔵 **QUEUED** — has a finished PRD and is in the Autopilot (Ralph) build queue
>   right now; will be built automatically in order (see §12).
>
> **Audit note (2026-06-05, two passes):** this catalog was re-audited against the
> actual codebase. Pass 1 flipped: Notify threshold, branch picker, message-to-PRD,
> clarifying questions, Learned Oracle, capability gate, Sentinel review+explainer,
> GitLab linking, idle reaper, voice/Whisper. **Pass 2** (deeper, after operator
> pushback) additionally flipped: **"Request an MCP"** (form + server `mcp_requests/`),
> **Transport-first Add-MCP/Paste-JSON**, and **background sandbox warmup + optimistic
> "chat while it boots"** (`sandbox_warmup_controller`). The only remaining 🟡s in
> those areas are the server-side warm *pool* and the community *submit-your-YAML*
> client UI (its server overlay exists). Lesson: searching only server overlays
> missed client-side implementations — both layers must be checked.

---

## 0. The one-liner & positioning

**GoCode — code from anywhere. Your phone is now your IDE.**

A mobile-first AI coding companion. You run **real agentic coding sessions from
your phone**; your own private self-hosted server does the heavy lifting in
isolated sandboxes. You **bring your own LLM key** — *we don't take a cut on your
LLM usage* — and (soon) you can even run **free cloud models or a fully on-device
model with no key at all.**

**Who it's for — the vibe coder's dream:**
- Kick off, steer, and ship coding work from a phone — on the couch, on a walk,
  on a flight — not chained to a laptop.
- "Set and forget": fire an autonomous loop, lock your phone, get a **native push
  notification** when it's done (or when it needs you).
- Bring your own brain (LLM) and your own tools (MCPs); your data stays in **your**
  server, isolated per user.

### What sets us apart (the headline differentiators)
1. **Phone-native agentic coding** — not a chat toy; real sandboxed agent runs with
   git, tools, and autonomous loops, driven from mobile.
2. **Cross-device "Notify" + chat sync** — your desktop IDE (Cursor / Claude Code /
   OpenCode) pings your phone when it finishes, and you can **continue that chat on
   your phone.** Nobody else does the desktop→mobile handoff like this.
3. **You own the economics** — BYO LLM key, BYO server. We never meter your tokens.
   (Plus upcoming free cloud + on-device model lanes = *not reliant on a paid LLM*.)
4. **Autopilot (autonomous loops) on ANY model** — fire-and-forget multi-step builds
   that run on Claude, GPT, Gemini, Ollama, OpenRouter — your choice.
5. **A second-opinion reviewer (Sentinel)** built in — a *different* AI model
   double-checks the agent's work to catch mistakes.
6. **Self-provisioning tools (MCP catalog)** — add/manage agent tools from the app;
   strict per-user isolation so no one sees your projects/secrets/chats.
7. **Soon: works on a plane** — offline cache + an on-device read-only model =
   genuinely usable with zero connectivity.

> **Naming note for marketing.** Internal docs say "PocketHands" and "Ralph";
> the **user-facing** names are **GoCode** and **Autopilot**. Use those externally.

### Signature use-case scenarios (for ads / app-store screenshots / landing hero)
Concrete "a-ha" moments that sell the product better than a feature list:
1. **The pre-meeting save** — Last-minute fix needed before a big meeting: open
   GoCode on your phone, fire the change, ship it — crisis solved from your pocket.
2. **The airplane launch** — About to board: kick off an Autopilot job, fly, land,
   and **the work is done** — it ran on your server in the background the whole time.
   (And with Offline Ask, you can even *think through* a project mid-flight.)
3. **The coffee-break ping** — You walk away while your agent runs; GoCode **buzzes
   your phone the second it's done or needs you** — never babysit a run again.
4. **Plan-mode-but-real** — Most apps have "Plan mode." GoCode has **Autopilot**:
   describe what you want in plain language, GoCode turns it into a PRD and a real
   autonomous loop **builds it** — plan mode that actually ships code.

---

## 1. Notifications & cross-device sync — *the gateway feature*

This is the free, sticky hook that markets the paid app: your computer's coding
agent finishes → your phone buzzes → you can act on it from anywhere.

- ✅ **GoCode Notify (cross-device push)** — Get a native phone notification the
  moment a coding agent on your computer **finishes a turn, goes idle, errors, or
  completes a loop.** Works with **Cursor, Claude Code, OpenCode**, and Autopilot/
  Homer loops. Three trigger types: automatic runtime hooks, explicit "ping me" MCP
  tool calls, and loop-lifecycle hooks. Installs in seconds via the `@trygocode/
  notify` CLI. *(Differentiator: turns any desktop AI tool into something that
  reaches your pocket.)*
- ✅ **Native, source-labelled, deep-linked notifications** — banners say **which
  IDE/agent** finished (e.g. "Cursor — Agent finished", "OpenCode", "Claude",
  "Autopilot"), render as real OS heads-up banners **even when the app is open**,
  and **deep-link straight into the relevant chat** on tap.
- ✅ **Branded notification sound** — a custom "rising bubble" alert tone plays by
  default for every user (foreground banner + background OS notification), across
  Android + iOS. 100% original audio (no license risk). Foreground wiring is shipped
  in-app (`foreground_push_presenter.dart` — `gocode_foreground_alerts_v2` channel +
  bundled `res/raw/gocode_notify.ogg` / `ios/Runner/gocode_notify.caf`); the
  background/cold-start path adds the FCM `android`/`apns` sound blocks in
  `build_payload`. *(Deploy asterisk: the server `dispatcher.py` overlay must be
  deployed to WSL + rebuilt for the background sound to ride live pushes — code is
  built.)* *(PRD: `POCKETHANDS_NOTIFICATION_SOUND_PRD_2026-06-05.md`; asset:
  `brand-assets/notification_sound/`.)*
- ✅ **IDE Chat Sync (Cursor / Claude Code / OpenCode)** — Optionally push your
  *current* desktop IDE chat to your own GoCode server so you can **read it on your
  phone.** Ships as a separate, opt-in `@trygocode/sync` package; OFF by default,
  double-gated, current-session-only, with **redaction + size caps** (privacy-first).
- ✅ **Continue-in-GoCode** — Take a read-only synced IDE chat (Cursor/Claude/
  OpenCode) and **promote it into a live, editable GoCode conversation** seeded with
  the transcript — so you literally pick up your desktop session on your phone.
  *(Differentiator: true desktop→mobile session handoff.)*
- ✅ **Auto-push to git after a prompt** — When a run finishes, GoCode can
  auto-commit + push with an **AI-generated commit message** (covers your dev
  machine and server sandboxes). OFF by default, branch-guarded, never force-pushes.
- ✅ **Pull-before-push + AI-Solve conflict resolution** — Before auto-pushing it
  does `git pull --rebase --autostash`; on conflict it safely restores your tree,
  sends a deep-link notification, and offers **AI-Solve** to let the chat's AI
  resolve the conflict (asking you when unsure). Never force-pushes, never silently
  auto-resolves.
- ✅ **Two-way settings sync** — Notify/settings changes propagate across your
  devices with the server as the single source of truth.
- ✅ **Free standalone notify utility (the funnel product)** — `@trygocode/notify`
  is genuinely useful on its own and **free forever**: install it, keep your
  existing Cursor/Claude/OpenCode setup, and get phone pings when a session
  finishes — no GoCode app required. It's a `Stop`-hook + MCP-tool combo (the
  notify hook is a harmless fire-and-forget exit-0 hook, so it coexists with any
  loop-continuation hooks a user already runs). *(This is the marketing on-ramp:
  free tool → solves a real pain → introduces people to the GoCode app.)*
- ✅ **Configurable "notify after N minutes" threshold** — Set a minimum run
  duration before a notification fires (skip pings for trivial 5-second turns).
  Implemented: `minDurationSeconds` with a `_pickMinDuration` picker in Notify
  settings + server serialization. *(Cross-device "change from the desktop CLI too"
  propagation is the remaining slice.)*
- ✅ **Connect GoCode to your OWN self-hosted Obsidian / MemPalace (or any MCP)** —
  Point the agent at your own machine's vault, fully host-agnostic (Mac, Windows,
  Linux — whatever exposes the endpoint): **disable** the built-in `obsidian` /
  `mempalace` entries (Global MCPs screen → opt-out toggle, `global_mcps_screen.dart` +
  `mcp_optout_confirm_dialog.dart`), then **Add MCP → paste an HTTPS/SSE URL** to an
  MCP you expose from your machine (e.g. over Tailscale/ngrok/any tunnel). Any
  `url`-based remote MCP is always accepted as portable (`mcp_classify.dart` → remote =
  portable: the sandbox reaches it over the network; self-hosting is yours). A
  **project/microagent rule** tells the AI to use it. **This covers BOTH read AND
  write** — expose a write-capable Obsidian/MemPalace MCP and the agent writes straight
  into your vault. No new feature, no daemon, nothing host-specific. Works today.

---

## 2. Chat & agent experience

- ✅ **Unified chat with Autopilot auto-routing** — One composer. Send a message and
  GoCode auto-routes between a **normal agent turn** and an **autonomous loop
  (Autopilot)** using heuristics + an optional LLM classifier — no mode toggle to
  fumble.
- ✅ **In-chat git bar + "Review & Merge" sheet** — A collapsible git bar and a
  Review & Merge sheet let you pull/push/merge finished work and **open PRs directly
  from the conversation.**
- ✅ **Always-visible branch indicator + tap-to-switch picker** — An always-present
  branch chip in the chat window shows the current push target; tap it for a
  searchable **list of all branches** to pick where work lands. Implemented:
  `chat_branch_chip.dart` + `git_branches_service.dart` (`/git/branches/search`,
  per-user-isolated) wired into the chat screen.
- ✅ **Editable chats + sandbox recovery** — Old chats stay continuable: opening one
  proactively **re-warms its sandbox**, and sending into a reaped sandbox offers
  **"Restart & continue"** — your history is never a dead end.
- ✅ **Share-to-app image intake** — **Share an image from any app** (Photos,
  screenshot, browser) into GoCode via the OS share sheet, then attach it to a new
  or existing chat. *(Great for "fix this UI" from a screenshot on the go.)*
- ✅ **Model badge + per-chat model** — Each chat shows which model it's using; pick
  a different LLM profile per conversation.
- ✅ **@-autocomplete, file upload, composer drafts** — Quality-of-life: @-mentions,
  attach files, and drafts that survive navigation.
- ✅ **Message-to-PRD → auto-Autopilot (the flagship)** — Describe what you want in
  plain language (even vaguely); GoCode **synthesises a PRD and starts an autonomous
  loop on it** — no `/ralph` command needed — and you can **view the generated PRD in
  one tap**. Implemented: `manual_autopilot_action.dart` (Run-on-Autopilot override),
  `autopilot_routing.dart` (heuristic + classifier routing), and `ralph_prd_sheet.dart`
  (`showRalphPrdSheet`, wired in `chat_screen.dart`). *(Positioning: "plan mode"
  except it actually builds the thing — our single biggest selling feature.)*
- ✅ **Native clarifying questions (done tastefully)** — When a request is genuinely
  vague or needs a preference, GoCode asks a **structured question** (pick an option
  or type your own) — only when it truly needs the info. Implemented: `question_card.dart`
  + `answer_round_service.dart` wired into the chat screen. Answers feed the Learned
  Oracle (§3).

---

## 3. Autonomy — Autopilot (autonomous loops)

- ✅ **Autopilot on ANY model** — Autonomous, multi-step "set-and-forget" loops run
  on **any** LLM profile (Claude, GPT, Gemini, Ollama, OpenRouter, …) inside your
  isolated server sandbox — not locked to one vendor. Pick a **default Autopilot
  model** in settings. *(Differentiator: fire a build, lock the phone, get notified
  when it's done — on the model you choose.)*
- ✅ **Autopilot status surfaces** — Composer status strip, app-bar action, active-
  loop view, and a status pill so you always know what your loop is doing.
- ✅ **Active Runs screen** — See your in-flight autonomous runs at a glance.
- ✅ **Concurrent loops** — Run **multiple Autopilot loops at once** across different
  chats and projects, each in your isolated per-user sandbox. (Concurrency is
  capped by tier — see the business notes — but multi-loop is supported.)
- ✅ **Learned Oracle — auto-decides in YOUR style** — Built-in baseline decision-
  maker, plus a **per-user oracle that learns from your past answers** and, when its
  **confidence is high enough**, answers a loop's clarifying question **the way you
  would** — escalating back to you when unsure. Implemented server-side: full `oracle/`
  module (`engine.py`, `calibration.py` confidence/Brier stats, `embeddings.py`
  semantic recall, `store.py` append-only `decisions.jsonl`), **per-user isolated**
  at `/.openhands/users/github:<id>/oracle/`. *(What makes "set and forget"
  trustworthy over time.)*
- ✅ **Agentic capability gate** — Blocks non-tool-calling models from agentic roles
  via a pre-flight tool-calling probe. Implemented: `capability_probe_service.dart`
  wired into the LLM Profiles screen.

---

## 4. Code quality — Sentinel (second-opinion reviewer)

- ✅ **Sentinel review (BYO review model)** — A built-in **independent second-opinion
  reviewer that uses a DIFFERENT AI model** from the one that wrote the code. Each
  user points it at **their own** LLM key. Implemented: "Default Sentinel Review
  Model" tile + `sentinel_sync_chip.dart` (GoCode→Sentinel profile sync status) +
  per-user scoped `SENTINEL_JWT`. *(Carries a deploy asterisk — depends on the
  sibling Sentinel-repo PRD; the GoCode-side wiring is built.)* *(Differentiator:
  most tools grade their own homework; GoCode brings a second brain.)*
- ✅ **Sentinel explainer UI** — In-app "About Sentinel" copy explaining it's an
  independent second-opinion reviewer using a different model. Implemented:
  `sentinel_strings.dart` + the Global MCPs row description.

---

## 5. Tools & configuration — MCP catalog & agent config

- ✅ **Out-of-the-box trusted MCPs (plug & play)** — A curated set of vetted agent
  tools you can toggle on per account — no config wrangling. Headliners include
  **Sentinel** (second-opinion code review), **Marionette** (drive/test Flutter
  native apps), and **Playwright** (browser automation / web E2E), plus core
  utilities. *(Differentiator: agentic tools that "just work" on a phone-driven
  agent, isolated to you.)*
- ✅ **Global MCPs (opt-in)** — Turn agent tools (MCP servers) on/off for your
  account from the app. Core catalog MCPs can be enabled per user.
- ✅ **Per-user MCP isolation** — Your MCP containers, projects, secrets, and chats
  are **scoped to you** (JWT identity `github:<id>`); two users on one server never
  see each other's anything. *(Non-negotiable invariant.)*
- ✅ **Self-provisioning MCP catalog** — The app + repo let you add/modify MCP
  servers via a validated YAML catalog (rejecting unsafe configs: privileged,
  host-network, host mounts, `:latest`, etc.), then hot-reload them.
- ✅ **Agent config sync / import** — Import the portable subset of your **Claude /
  Cursor agent config** into your GoCode namespace; sync rules/skills.
- ✅ **Rules, system prompt, memory, DBMCP project screens** — Manage global rules,
  a custom system prompt, knowledge/memory, and database-MCP project bindings.
- ✅ **"Request an MCP"** — Don't see the tool you need? Tap **"Request an MCP"** and
  send the admin a light request (name, where it lives, transport, why). Also offered
  from the "non-portable MCP blocked" dialog (pre-filled). Implemented:
  `mcp_request_form_screen.dart` + `mcp_request_service.dart` + `_RequestMcpButton`
  (wired in `global_mcps_screen.dart`), server `mcp_requests/` overlay (user + admin
  routes, storage). *(This is the "Request MCP" button on the Recommended MCPs page.)*
- ✅ **Transport-first Add-MCP (Remote URL / stdio / Paste JSON)** — Add MCPs by
  pasting JSON or specifying a transport, with preview + classification.
  Implemented: `mcp_paste_import_screen.dart` + parser/classifier.
- 🟡 **Community MCP Catalog — *submit-your-own-YAML* client UI** — The **server** is
  built (`mcp_community/` overlay: validator, catalog writer, user + admin routes,
  storage), but the **Flutter "Submit New / My Submissions" screen with live YAML
  preview is not yet built** — this is the genuine remaining slice. *(Distinct from
  "Request an MCP" above, which is shipped.)*

---

## 6. Git & providers

- ✅ **GitHub OAuth login** — Sign in with GitHub; your identity + repos flow through.
- ✅ **All-pages project listing** — Your full repo list is fetched across pagination
  and de-duplicated across providers (no more "only 60 projects" truncation).
- ✅ **GitLab linking (multi-provider git)** — Link a GitLab account in Settings →
  Linked Providers and see **both GitHub and GitLab repos** (badged by provider).
  Implemented: full `linked_providers/` feature (service, controller, screen, merge
  dialog) + `gitlab_link_service.dart` + link/unlink endpoints. *(Deploy asterisk:
  returns `gitlab_oauth_not_configured` until the operator sets the GitLab OAuth env
  vars on the server — code is built, server config is the remaining step.)*
- ✅ **In-chat PR creation + merge** — Open and merge PRs from the conversation
  (see §2 Review & Merge).

---

## 7. Performance & reliability

- ✅ **Editable chats / sandbox re-warm** — (see §2) old chats re-warm their sandbox
  so you can continue them instantly.
- ✅ **Background sandbox warmup + optimistic chat ("chat while it boots")** — New
  chats open the **real chat screen immediately** (client-side conversation UUID,
  honoured by the server) and warm the sandbox **in the background** — so you can
  **type, dictate (voice), and attach photos right away**; your first send is held
  until the sandbox is ready, then auto-flushed, with a small inline "warming up"
  pill (never a blocking full-screen spinner). Implemented: `sandbox_warmup_controller.dart`
  + optimistic-bubble UI in `chat_screen.dart` (the "Issue 8: warm up while typing"
  batch). *(This is the experience you built across multiple loops — it's done.)*
- 🟡 **Server-side warm POOL + image pre-pull** — pre-booted spare containers waiting
  *before* you even open a chat (further shaves cold-start). The user-facing
  "chat-while-warming" above does NOT depend on this; the pool is a pure server
  optimization and is the only remaining warm-start slice.
- ✅ **Idle sandbox reaper** — Background cleanup of idle per-user sandboxes without
  losing history or the ability to resume — keeps the server healthy under many
  users. Implemented: `idle_sandbox_l.py` overlay (`reap_idle_sandboxes` tick,
  Dockerfile.v41). *(Deploy asterisk: dark-by-default behind `OH_SANDBOX_REAPER_ENABLED`
  — code shipped, just needs the flag enabled.)*
- ✅ **Docker engine reliability + host diagnostics** — Operational hardening plus a
  read-only host-diagnostics surface for debugging the server.

---

## 8. Knowledge & memory

- ✅ **MemPalace per-user auto-mining** — Your **semantic memory** (past chats + code)
  is automatically mined on an interval so the agent can recall "how did we do X last
  time?" across sessions. Deployed and running.
- ✅ **Knowledge Store Health** — A Settings screen showing the health of your
  knowledge stores (MemPalace / Obsidian), with correct detection and a privacy
  `local_only` mode that doesn't probe your self-hosted local vault.

---

## 9. UX, navigation & per-project settings

- ✅ **Home overhaul** — Material 3 nav bar, greeting card, Autopilot status strip,
  collapsible "Recent chats," capped projects section, **local fuzzy search with an
  AI search fallback**, and scope filter chips.
- ✅ **Navigation overhaul** — Correct platform back behavior + a responsive settings
  hub (single-column on phones, two-column on tablets/large screens).
- ✅ **Per-project settings (per-repo overrides)** — Override global defaults per
  repository: LLM profile, git-publish, notifications, and phone-push settings.
  Conservative defaults (Create-PR OFF, auto-publish OFF, protected-branch guard ON).
- ✅ **Theming** — App theme controls, plus Autopilot-mode chat theming.

---

## 10. Auth, isolation & privacy

- ✅ **GitHub OAuth, 30-day JWT** — Primary identity `github:<id>`.
- ✅ **Strict per-user isolation** — Chats, settings, secrets, MCP config, sandboxes,
  and knowledge are all namespaced per user. *(A core promise — two users on one
  server are invisible to each other.)*
- ✅ **Privacy-first sync** — IDE chat sync is opt-in, double-gated, current-session-
  only, redacted, and size-capped. Secrets stay in secure storage, never in caches.
- ✅ **Open-source license compliance** — No PolyForm/enterprise code bundled;
  attribution shipped (`THIRD_PARTY_LICENSES.md`, in-app About → Open-source
  Licenses: "OpenHands (server runtime, MIT)").

---

## 11. Input modalities

- ✅ **Voice input (Whisper / WisprFlow-grade dictation)** — Dictate prompts into the
  composer with server-side Whisper speech-to-text, with context injection (history,
  code symbols, **personal dictionary**) for **WisprFlow/Cursor-grade accuracy**.
  Implemented: server `transcription/` overlay (`backends.py`, `context.py`,
  `dictionary.py`, `router.py`) + `mic_button_controller.dart` wired into the chat
  composer.
- ✅ **Image attach** — Attach images to chats (incl. via OS share sheet, §2).

---

## 12. Roadmap — QUEUED (PRDs written, in the Autopilot build queue)

These three are **next up**, building automatically in order. They turn GoCode from
"great when online" into "usable anywhere, on any budget."

- 🔵 **Offline cache / local-first** *(building now)* — Launch and use the app
  **offline** (after one online launch): read old chats, browse projects, view
  settings instantly from a local cache; a **real offline indicator**; and **queue
  prompts offline** that auto-flush to your server on reconnect. Also makes
  navigation snappier. *(PRD: `POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md`)*
- 🔵 **Offline Ask — on-device local model** *(queued #1)* — Download a small local
  model **inside the app**, then **ask questions about a project completely offline**
  (the flight scenario): grep/read your locally-available files and get answers, with
  a **guaranteed read-only, cannot-touch-your-files** safety promise (the model
  physically has no edit tool). *(PRD: `POCKETHANDS_OFFLINE_ASK_LOCAL_MODEL_PRD_2026-06-05.md`.
  Edit-capable local "worker" mode is explicitly a separate FUTURE PRD.)*
- 🔵 **Free cloud models + no-setup BYO-key** *(queued #2)* — Add popular **free
  cloud providers** (Groq, OpenRouter free router, Gemini, Cerebras, NVIDIA NIM,
  OpenCode Zen) to the provider picker — **BYO-key at the top** — each with a
  **"get a free key in ~60s" wizard**, plus first-class OpenAI-compatible / local-
  network endpoints. Kills the blank "set up an LLM" wall so the app **works out of
  the box** and is **no longer reliant on a paid LLM**. *(Operator pays nothing —
  BYO-key per user is free, legal, and scales; PRD:
  `POCKETHANDS_FREE_CLOUD_MODELS_BYOK_PRD_2026-06-05.md`)*

> **Combined story for marketing:** *"Bring your own key, use a free cloud model, or
> run a model right on your phone — GoCode works online, offline, and on any budget."*

- ✅ **Autopilot "Shared Spine" — one engine, every trigger** *(SHIPPED — guarantee
  + smoke-test harness landed)* — A verification/wiring layer guaranteeing that
  **every way an Autopilot loop can start** — auto-fired from a normal chat, the
  in-app message→PRD flow, launched from your IDE (Remote-Autopilot-Launch), or
  composed with Dynamic Workflows — funnels through **one shared spawn/synthesis
  path** (`_spawn_loop`) and inherits the **same Oracle, same guardrails, same
  notifications, and the same per-user subagent-spawn capability**. So if we change
  the loop logic once, it changes everywhere — now **proven by end-to-end smoke
  tests** that fail CI if a path forks. **Coverage:** six hard invariants
  (INV-1..INV-6: one spawn fn, one synthesis fn, one notify path, one oracle, one
  capability set, one guardrail driver) + seven smoke tests (SM-1 baseline, SM-2
  app auto-fire (Flutter), SM-3 IDE-launch equivalence, SM-4 cross-path
  equivalence, SM-5 oracle parity, SM-6 Dynamic-Workflows inheritance, SM-7
  RED-on-leak isolation). SM-1..SM-5 + SM-7 are **live**; SM-6 is `skip`-with-TODO
  pending the DW inheritance stub. Also fixes the audit nits: notification base
  titles → "Autopilot" (not "Ralph"), surfacing synthesis-time clarifying questions
  as a first-class response, **asking more eagerly at synthesis** (confirm intent
  upfront whenever genuinely unsure), and a **dedicated, distinctly-labelled push
  for every question/halt/done type** (setup-question vs in-loop-question vs paused
  vs finished — all Autopilot-badged so you always know what's what). *(Integration
  + tests, not new surface — the underlying Autopilot pipeline was already SHIPPED;
  §2–3 above. PRD: `POCKETHANDS_AUTOPILOT_SHARED_SPINE_PRD_2026-06-05.md`;
  maintainer map: `POCKETHANDS_AUTOPILOT_SHARED_SPINE_SUMMARY.md`.)*

- 🔵 **Front-Loaded Clarification — answer once, then walk away** *(PRD written)* —
  Kills "notification drip-feed." After the PRD is synthesized but **before** the
  loop starts grinding, an **adaptive pre-flight sweep** reads the *whole* plan and
  surfaces **all** material ambiguities in **ONE batched question round** — and is
  smart enough to **ask nothing at all when the request was already clear** (no
  card, no speed-bump). It pre-seeds the answers so later iterations never re-ask,
  eliminating the old "ping you again every few hours when a new task trips over a
  fresh ambiguity" problem. Plus **notification coalescing**: if a few genuine
  blockers *do* land close together mid-run, they merge into a single "N questions
  need you" push instead of N separate buzzes (same-kind only; halts and human-only
  blockers still fire immediately and stay distinctly labelled). Net effect: **clear
  it all up early, then run quiet** — the literal answer-once-then-walk-away promise.
  *(Builds on the Shared-Spine push labels + eager-ask; shares the existing question
  schema + Oracle. PRD: `POCKETHANDS_FRONTLOADED_CLARIFICATION_PRD_2026-06-05.md`.)*

- ✅ **Remote Autopilot Launch — fire a server-side loop from your IDE** *(ships in
  `@trygocode/notify` ≥0.2.0; deploy asterisk — see below)* —
  From your desktop IDE (Cursor / Claude Code / OpenCode), hand a big multi-step
  build off to **your own GoCode server**: a new `gocode-notify launch` command (alias
  `autopilot`) + a `gocode_launch_autopilot` MCP tool + skills/rules teach the desktop
  agent to **offload the job server-side** when you ask. **Close your laptop and walk
  away** — the loop runs in your isolated sandbox, shows up in the phone app's Active
  Runs (badged "Launched from Cursor"), and **buzzes your phone when it's done or needs
  you.** Reuses the existing `@trygocode/notify` `gck_` pairing (no new login); the
  server bridges the trusted key → a short-lived loop credential (no OH JWT ever
  lands on the desktop). Reads **no chat content** — only the explicit task you hand
  it — so it ships in the **base** notify package (`@trygocode/notify` ≥0.2.0).
  Implemented: server `POST /api/v1/notify/launch` (gck_-authed, OH-JWT mint bridge,
  origin labelling, rate-limit + `ralph:start` gate) + `GET /api/v1/ralph/active`;
  CLI `launch.ts` / `gocode-notify launch`; MCP `gocode_launch_autopilot`; setup
  skill/rule install; app Active-Runs discovery + "Launched from <IDE>" badge +
  completion/halt deep-link. *(Deploy asterisk: tag-triggered npm auto-publish
  (`.github/workflows/notify-publish.yml`) is built — it goes live once the operator
  adds the one-time `NPM_TOKEN` repo secret; see `GOCODE_NOTIFY_MANUAL_STEPS.md` §5b.)*
  *(Distinct from IDE Chat-Link, which streams a read-only transcript the other way;
  and from Dynamic Workflows, which is wide/concurrent — this is the deep/sequential
  Autopilot loop, launched remotely. PRD:
  `POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md`; shipped-pipeline summary:
  `POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_SUMMARY.md`.)*

- ✅ **Dynamic Workflows (Fan-Out hardening layer)** *(SHIPPED — code-complete)* — For a hard,
  **wide** task (audit every file, generate a 100-item checklist, review N modules),
  the agent can **fan out 50–110 cheap worker agents concurrently** — decompose →
  fan-out → synthesize — and return one merged answer, with a **live progress tile**
  (stage, workers done/ok, token burn). Two trigger lanes: **LLM-aware** (the agent
  picks it when the task shape fits, via a microagent rule) and **explicit**
  (one-tap "Run as Dynamic Workflow" + `/workflow`). **Zero algorithm duplication** —
  GoCode consumes the *shared* `@bigsms/claude-workflows` MCP whose engine lives in
  the `claude-pty-bridge` repo (one shared source of truth); the key/endpoint stay
  local per user. Per-user creds isolation + a `maxAgents` cost guardrail clamped to
  `[1, 110]`. *(Orthogonal to Autopilot: Autopilot is deep/sequential, Dynamic
  Workflows is wide/concurrent — they compose. PRD:
  `POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md`; shipped summary:
  `POCKETHANDS_DYNAMIC_WORKFLOWS_SUMMARY.md`.)*

- ✅ **Install APK (Replit-style on-device install)** *(deploy asterisk — code
  complete T-IA1…T-IA8; server image build + on-device E2E remain)* — A
  **"Install"** button on a project that detects an installable **Android** repo
  (Flutter / native Java/Kotlin / RN / Capacitor), has the **server build a RELEASE
  APK** as a middle-man, streams it to the phone, and **installs it on-device** —
  then flips to **"Open"** if already installed. SOLID detection gate (only shows
  for genuinely buildable Android repos). Per-user isolated build farm with
  temp-checkout cleanup, a **bounded build worker pool** (N concurrent + 1/user
  in-flight), a **24h TTL reaper** for output APKs, and a **low-disk guard** that
  refuses new builds cleanly. Live **timed** build sheet (clone → build → transfer
  → install). Build failures from real repo/setup issues surface a dialog with
  **"Send to AI"** → the agent reads the error + code context, fixes it if capable,
  then tells you to re-Install. **Android-only for v1; iOS later.**
  *(PRD: `POCKETHANDS_BUILD_AND_INSTALL_APK_PRD_2026-06-05.md`; shipped summary:
  `GOCODE_APK_BUILD_INSTALL_SUMMARY.md`.)*

### Genuinely not-built-yet (the real 🟡 list after the audit)
- 🟡 Full **hybrid local-project mode** — download chosen repos for **edit-capable**
  local work (biggest effort; distinct safety design; future PRD).
- 🟡 **Server-side warm POOL + image pre-pull** — the *user-facing* background-warmup
  + chat-while-booting experience is **shipped** (`sandbox_warmup_controller`); only
  the pre-booted spare-container *pool* remains.
- 🟡 **Community MCP Catalog *submit-your-YAML* client UI** — server overlay shipped;
  the Flutter "Submit New / My Submissions + live YAML preview" screen is not built.
  *(Note: "Request an MCP" and transport-first Add-MCP/Paste-JSON ARE shipped.)*
- 🟡 **Cross-device notify-threshold propagation** — the threshold setting is shipped;
  changing it from the desktop CLI and syncing everywhere is the remaining slice.
- ✅ **Connect to your own self-hosted Obsidian/MemPalace (read AND write)** — SHIPPED.
  Disable built-ins + Add an HTTPS/SSE MCP you expose from any machine + a project rule.
  Host-agnostic; covers write-back by exposing a write-capable MCP. *(See §6.)* — no
  separate daemon needed.
- 🟡 **Commercial launch scaffolding** — landing page, Stripe billing (Free / Pro /
  Power tiers), entitlements + webhooks. *(Operational TODOs remain: trademark,
  entity, EULA/privacy, store submissions — see the Business & GTM notes doc.)*

> **Deploy-asterisk items (code shipped, server step remains):** Sentinel multi-tenant
> review (sibling Sentinel-repo PRD), GitLab linking (set GitLab OAuth env vars),
> idle reaper (enable `OH_SANDBOX_REAPER_ENABLED`). These are ✅ in their sections
> with the asterisk noted.

---

## 13. Differentiator cheat-sheet (for landing copy / app-store blurb)

| # | Hook | Why it's rare |
|---|---|---|
| 1 | **Your phone is your IDE** | Real sandboxed agentic coding from mobile, not a chat toy |
| 2 | **"Plan mode" that actually ships** | Type a vague ask → GoCode writes a PRD → Autopilot **builds it** (message-to-PRD). Our flagship. |
| 3 | **Desktop → phone handoff** | Cursor/Claude/OpenCode ping your phone *and* you continue the chat there |
| 4 | **You own the economics** | BYO LLM key + BYO server; we never meter your tokens |
| 5 | **Autopilot on any model, many at once** | Fire-and-forget loops on Claude/GPT/Gemini/Ollama; multiple concurrent |
| 6 | **A second AI reviews the first** | Sentinel uses a *different* model to catch mistakes |
| 7 | **An oracle that learns YOUR style** | Auto-answers loop questions the way you would, the more you use it |
| 8 | **Plug-and-play trusted tools, isolated** | Sentinel/Marionette/Playwright + more, per-user isolated |
| 9 | **Works on a plane** *(soon)* | Offline cache + on-device read-only model; free cloud models too |
| 10 | **Set-and-forget** | Lock your phone, get a native push when the work is done or needs you |
| 11 | **Free funnel utility** | `npx @trygocode/notify` — phone pings for any AI coding tool, free forever |

> **Maintenance:** update this file whenever a 🔵/🟡 ships (flip to ✅) or a new PRD
> is queued. It's the truth source — keep it honest, keep it current.
