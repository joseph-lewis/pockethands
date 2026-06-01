---
tags: [project-doc, openhandapp, sandbox, performance, isolation, prd, ui, ralph-mode, theming]
date: 2026-06-01
status: planned
---

# PocketHands/GoCode — Warm-Sandbox Fast Chat Start + Ralph-Mode Chat Theming (PRD)

> **Scope note (added 2026-06-01, human-directed):** this PRD now covers TWO
> related deliverables that ship together: **(A)** the warm-sandbox fast
> chat-start work (§1–§11 below, unchanged) and **(B)** a Ralph-mode chat-UI
> theming pass (§12) that makes it obvious at a glance when a chat is in
> Ralph mode by recolouring the chat page to Ralph's orange brand and giving
> the empty chat a Ralph-specific placeholder. **§12 is independent of the
> server work** — it is a pure Flutter client change and can land/ship on its
> own even if the warm-sandbox milestones are deferred. Read §12 + its ground
> truth (§12.2) before touching any chat-screen widget.

## 1. Summary

When a user taps "Start chat", the app currently waits 20–60s before the chat
is usable, because each chat **cold-boots a fresh per-user Docker sandbox on
demand**: create the `agent-server` container → clone the repo → checkout the
branch → inject the user's git token + LLM creds → start the agent. That cold
boot is what guarantees per-user isolation (AGENTS.md rule #3), but it is far
too slow for the product's bar.

**North-star target: a brand-new chat is fully ready to accept and send a
first message in ≤ 15 seconds, p50, with a stretch goal of ≤ 8s for the common
"resume my recent repo" case — WITHOUT weakening per-user isolation.**

This PRD delivers that via four server-side levers, each of which preserves
isolation because the user's identity/creds/repo are only ever bound to a
sandbox **at start time**, never pre-baked:

1. **Warm sandbox pool** — keep a small number of *generic, unassigned*
   agent-server containers already booted and idle. At chat-start we *claim*
   one and inject the user's creds/repo/JWT-scoped identity (the same env-var
   injection that happens today), so the per-second-expensive container boot is
   already paid for. An unclaimed pool container has **no** user identity
   stamped on it.
2. **Resume-over-create** — when the user already has a paused sandbox for the
   same repo, `unpause` it instead of creating a new container. Resume is
   seconds; create is tens of seconds.
3. **Image pre-pull + warm cache** — ensure the `agent-server` image is always
   present locally and the repo's git objects are cached, so boot never blocks
   on a registry pull or a cold clone.
4. **Optimistic chat UI + background warm-up** — the chat screen opens
   immediately, the user can type, and the first message is held and flushed
   the instant the sandbox reports ready (building on the client retry/"warming
   up" work already shipped 2026-06-01).

All four are **server-side (WSL) + a thin Flutter client change**. They must be
shipped behind flags/config so the pool can be tuned (or disabled) without a
redeploy, and they must NEVER let two users share a sandbox that carries
another user's identity, secrets, MCP set, or repo working tree.

## 2. Why now / the problem

- **Empirical**: the 2026-05-31 phone test showed a fresh chat taking long
  enough that the stream-start either timed out ("Server closed the stream
  before the sandbox was ready") or the user bailed. Even on success the
  20–60s wait is unacceptable for "send a quick message".
- **Product bar**: users will not wait > ~15s for a quick message. This is the
  single biggest UX cliff in the new-chat flow.
- **It is mostly fixed cost we pay every single time**: container create +
  agent-server cold start dominates. We pay it per chat even when the user is
  returning to a repo they used five minutes ago.

## 3. Current architecture (ground truth — read before changing)

> These are the real code paths as of the v30 image
> (`pockethands-openhands:e3d9abf-patches-v30`). All server files live on WSL;
> the Mac repo only holds Flutter + the `.pockethands-patches/v0/` overlay.

### 3.1 The cold-boot path

`openhands/app_server/app_conversation/live_status_app_conversation_service.py`
→ `LiveStatusAppConversationService._start_app_conversation()` is an async
generator that **streams** `AppConversationStartTask` updates to the client:

1. `_wait_for_sandbox_start(task)` — picks/creates a sandbox (see grouping
   strategy below), then `sandbox_service.wait_for_sandbox_running(...)` polls
   until the agent-server health endpoint is up
   (`sandbox_startup_timeout=120`, `poll=2s`).
2. `run_setup_scripts(...)` — clones the repo + checks out the branch inside
   the sandbox.
3. Builds the start-conversation request, POSTs it to the sandbox's
   `agent_server_url`/`api/conversations`.
4. Marks the task `READY` with the `app_conversation_id`, then flushes any
   queued pending messages.

### 3.2 Sandbox lifecycle

`openhands/app_server/sandbox/docker_sandbox_service.py` →
`DockerSandboxService`:

- `start_sandbox(sandbox_spec_id, sandbox_id)` — calls
  `pause_old_sandboxes(max_num_sandboxes - 1)` then
  `docker_client.containers.run(image=sandbox_spec.id, environment=env_vars,
  ...)`. **The per-user identity, session key, and creds are passed in
  `env_vars` at `run()` time** — notably `OH_CREATED_BY_USER_ID_0`
  (`CREATED_BY_USER_ID_VARIABLE`), `OH_SESSION_API_KEY` and the LLM/git creds.
- `resume_sandbox(sandbox_id)` — `container.unpause()`.
- `pause_sandbox(sandbox_id)` — `container.pause()`.
- `STARTUP_GRACE_SECONDS = 15`.

### 3.3 The isolation pivot (DO NOT BREAK)

`OH_CREATED_BY_USER_ID_0` is stamped on the container at creation and read back
by `_container_to_sandbox_info()` to set `created_by_user_id`, which
`valid_sandbox`/the github-oauth bearer-bypass uses to scope webhook callbacks
and ownership. **A pool container must therefore be created with NO
`OH_CREATED_BY_USER_ID_0` (and no user creds), and that identity must be set
  only when the container is claimed by a specific user.** Because that env var
  can't be mutated on an already-running container, the claim step must inject
  identity by a mechanism the agent-server reads *at conversation-start* rather
  than at container-boot (see §5.1 for the exact approach + the fallback).

## 4. Goals / non-goals

### Goals

- **G1**: p50 time-from-tap-to-"can send first message" ≤ 15s; stretch ≤ 8s
  for the resume-existing-repo case. Measured end-to-end on the phone against
  the live server.
- **G2**: Zero isolation regression. A pool/claimed sandbox must never expose
  user A's repo, secrets, MCP set, conversation history, or identity to user B.
  This is a hard gate — every milestone has an isolation test that must be
  green before it ships.
- **G3**: Tunable + safe-by-default. Pool size, TTLs, and the whole feature are
  controlled by env/config and default to a conservative value (small pool)
  that can be set to 0 (feature off → today's behaviour) without a redeploy.
- **G4**: Observable. Every claim/create/resume/evict logs a structured line
  with timing so we can prove G1 and debug regressions via host-diagnostics.

### Non-goals

- Not changing the LLM itself or model latency (that's the model's first-token
  time, separate from sandbox readiness).
- Not building a multi-host / k8s scheduler. Single WSL host, Docker, as today.
- Not pre-cloning *every* repo for *every* user (unbounded). Repo warm-cache is
  a shared bare-git object cache, not per-user working trees (§5.3).
- Not removing the cold-boot path — it remains the correctness fallback when
  the pool is empty.

## 5. Design

### 5.1 Lever 1 — Warm sandbox pool (the big win)

**Idea**: maintain `WARM_POOL_SIZE` (default e.g. 2) generic agent-server
containers in a `RUNNING`, **unclaimed** state. They are created with the
default sandbox spec and **no** user identity/creds. On chat-start, instead of
`containers.run(...)`, we **claim** a pool container and inject the user's
identity for THIS conversation.

**New module (overlay)**: `openhands/app_server/sandbox/warm_pool.py`
(`WarmSandboxPool`) — owns the pool lifecycle:

- `ensure_min()` — background task (asyncio loop, started from the app
  lifespan) that tops the pool back up to `WARM_POOL_SIZE` whenever it drops
  below, by creating generic containers via the existing `start_sandbox` path
  **with a `pool=true` label and NO `OH_CREATED_BY_USER_ID_0`**.
- `claim(user_context) -> SandboxInfo | None` — atomically pops an unclaimed
  pool container (Docker label check + an in-process asyncio lock to avoid
  double-claim), stamps it as owned by `user_context.user_id` via the
  **claim mechanism** below, removes the `pool` label, and returns it. Returns
  `None` if the pool is empty (caller falls back to cold create).
- `evict_stale()` — pool containers older than `WARM_POOL_TTL` (default e.g.
  10 min) that were never claimed are paused/removed so we don't leak idle
  containers or run a stale image after a deploy.

**The claim/identity mechanism (the isolation-critical part)**: a pool
container boots with no user. Two options, in order of preference:

- **Preferred — claim via the conversation-start request, not the container
  env.** The per-user identity that matters for a conversation
  (`created_by_user_id`, the user's git token, LLM creds, per-user MCP config)
  is already passed by `LiveStatusAppConversationService` into the
  conversation-start request and the setup-scripts step at *conversation*
  time — NOT only via container env. Verify (Ralph: confirm in the running
  container) that `OH_CREATED_BY_USER_ID_0` is the ONLY thing read solely from
  container env. If ownership tracking can be satisfied by a per-conversation
  field instead (e.g. recording ownership in the app DB keyed by
  conversation_id + user_id, and having `valid_sandbox` consult that for
  claimed-from-pool sandboxes), then a pool container never needs the env var
  rewritten and isolation holds trivially.
- **Fallback — recreate-with-identity is NOT a warm path**, so if (and only if)
  `OH_CREATED_BY_USER_ID_0` cannot be satisfied any other way, the pool only
  helps the *image-pull + base-image-warm* cost, and Lever 1 degrades to Lever
  3. In that case prefer investing in Lever 2 (resume) which has no such
  constraint. **Document the finding either way** — this verification is the
  first task and gates the rest of Lever 1.

**Isolation invariants for the pool (test every one):**

- A pool (unclaimed) container has `created_by_user_id == None` and carries no
  user git token, no LLM key, no per-user MCP config, no prior conversation.
- After `claim(user_A)`, the sandbox is owned by user A and a request carrying
  user B's JWT can neither read it, send to it, nor claim it.
- Two concurrent `claim()` calls never return the same container.
- A claimed container is never returned to the pool for reuse by another user
  (claim is one-way; on conversation end it follows the normal pause/remove
  path, it does NOT re-enter the unclaimed pool).

### 5.2 Lever 2 — Resume-over-create (cheapest win, no isolation risk)

**Idea**: when the same user starts a chat on a repo they recently used, the
sandbox for it may exist in a `PAUSED` state. `resume_sandbox()` (unpause) is
seconds; `start_sandbox()` (create) is tens of seconds. The grouping strategy
already has the plumbing (`_get_sandbox_grouping_strategy`,
`_find_existing_sandbox_for_strategy`), and `_wait_for_sandbox_start` already
has a "Resume if paused" branch.

**Tasks**:

- Make the start path **prefer an existing owned, paused sandbox for the same
  repo** before either claiming from the pool or cold-creating. This is
  inherently isolation-safe because the sandbox is already owned by THIS user
  (its `created_by_user_id` matches the JWT sub).
- Skip the repo clone/setup-scripts step when resuming a sandbox that already
  has the repo checked out at the requested branch (just `git fetch`/fast
  re-checkout if the branch differs). This is where most of the resume-time
  savings come from.
- Tune `pause_old_sandboxes` / eviction so a user's recent sandbox survives
  long enough to be resumable (TTL, e.g. keep paused for `RESUME_TTL`, default
  ~30 min) but doesn't leak forever. Respect `max_num_sandboxes`.

### 5.3 Lever 3 — Image pre-pull + repo warm cache

**Idea**: never let a boot block on a registry pull or a cold clone.

**Tasks**:

- **Image pre-pull**: on app startup (and after a catalog/image change),
  ensure the `agent-server` image (`ghcr.io/openhands/agent-server:1.22.1-…`
  / the configured sandbox spec image) is present locally; pull it if missing.
  A pool container can't boot fast if Docker has to pull first.
- **Repo object cache (shared, NOT per-user working trees)**: maintain a
  host-side bare-git mirror/object cache for repos that have been cloned
  before, so a clone into a fresh sandbox is a local `--reference` clone (fast)
  rather than a full network fetch. The cache stores git OBJECTS only (public
  refs); it must NOT store any user's working-tree changes, credentials, or
  private state. Per-user auth still happens at clone time via the user's
  token; the cache only accelerates fetching already-seen public objects.
  **If a repo is private to one user, do not seed a shared cache from it
  unless objects are provably non-sensitive** — when in doubt, skip the cache
  for that repo (correctness + isolation over speed).

### 5.4 Lever 4 — Optimistic chat UI + background warm-up (client, small)

Mostly shipped 2026-06-01 (NewChatController retry + "warming up" banner). Add:

- **Open the chat screen immediately on tap** (optimistic), showing the warm-up
  status inline in the chat (as a system/status row or the composer's
  disabled-with-spinner state) instead of a separate full-screen progress view,
  so it *feels* instant and the user can read/scroll while it warms.
- **Let the user type and queue the first message while warming**; flush it the
  instant the sandbox reports ready (the server already supports pending
  messages; the client should optimistically render the user's bubble and
  reconcile on ready).
- Keep the existing transparent retry for transient stream-close/5xx.
- This lever does not by itself hit G1 — it makes the remaining (shortened)
  wait feel non-blocking. Levers 1–3 do the actual time reduction.

## 6. Configuration (all env, all safe defaults)

Add to the app server config (overlay), each overridable via env in the
systemd unit / `.env` on WSL:

| Setting | Env | Default | Notes |
|---|---|---|---|
| Warm pool size | `WARM_POOL_SIZE` | `2` | `0` disables Lever 1 entirely (→ today's behaviour) |
| Warm pool TTL | `WARM_POOL_TTL_SEC` | `600` | evict unclaimed pool containers older than this |
| Resume TTL | `SANDBOX_RESUME_TTL_SEC` | `1800` | keep a user's paused sandbox resumable this long |
| Pre-pull on boot | `SANDBOX_PREPULL_IMAGE` | `1` | ensure agent-server image present at startup |
| Repo object cache | `REPO_OBJECT_CACHE_ENABLED` | `0` | start OFF; enable after isolation review |

Defaults must make the feature **safe to ship**: a tiny pool, conservative
TTLs, repo cache OFF until reviewed. The operator can raise `WARM_POOL_SIZE`
once stable.

## 7. Milestones (Ralph task order)

Ship in this order; each milestone is independently deployable and gated by its
own isolation test. **Do NOT proceed to M2/M3 until M0's verification is
written down.**

- **M0 — Isolation-pivot verification (BLOCKER, do first).** In the running
  agent-server container, confirm exactly what reads `OH_CREATED_BY_USER_ID_0`
  and whether per-conversation ownership can replace the container-env stamp
  (see §5.1). Write the finding into this PRD's appendix and into
  `pockethands/docs/`. The result decides whether Lever 1 is a full win or
  degrades to Lever 3.
- **M1 — Lever 2 (resume-over-create).** Lowest risk, no isolation change.
  Prefer resuming the user's own paused sandbox; skip redundant clone when repo
  already present. Add timing logs. **Expected: biggest practical win for
  returning users; should get the resume case under the stretch target.**
- **M2 — Lever 3 (pre-pull + image warm).** Pre-pull on startup; structured log
  proving the image is present before first chat. Repo object cache stays OFF
  (flagged) pending isolation review.
- **M3 — Lever 1 (warm pool).** Implement `WarmSandboxPool` per §5.1 using the
  M0-approved claim mechanism. Background top-up loop in app lifespan. Full
  isolation test matrix. Behind `WARM_POOL_SIZE` (default 2).
- **M4 — Lever 4 (client optimistic UI).** Flutter: open chat immediately,
  queue first message, flush on ready. Build on the existing retry/banner code.
- **M5 — Measure + tune.** Add a host-diagnostics command
  (`chat_start_timings`) that surfaces the last N start timings (claim vs
  resume vs cold, and total tap-to-ready). Confirm p50 ≤ 15s on the phone.

## 8. Testing / verification

**Isolation (hard gate — must be green at M1, M3):**

- Two-user test: user A claims/resumes a sandbox; assert user B's JWT cannot
  read, send to, resume, or claim it (expect 401/403). Reuse the multi-user
  gate harness from `POCKETHANDS_REMAINING_WORK_PLAN.md` (T-D2) where possible.
- Pool-container-has-no-identity test: a freshly created pool container has
  `created_by_user_id == None` and no user creds in env; after claim by A it is
  owned by A only.
- Concurrent-claim test: N parallel `claim()` calls return N distinct
  containers, never a duplicate.

**Performance (G1):**

- Instrument tap→ready end-to-end. Record p50/p90 across: cold (pool empty),
  pool-claim, and resume paths. Assert p50 ≤ 15s; report resume p50 vs ≤ 8s
  stretch.
- Run on the actual Pixel against the live server, not just unit timing.

**Functional:**

- Server unit tests for `WarmSandboxPool.claim/ensure_min/evict_stale` (mock
  Docker client) and for the resume-skips-clone branch.
- Flutter widget test: chat opens optimistically, first message queues, flushes
  on ready, and the warming banner clears.
- `WARM_POOL_SIZE=0` reproduces today's cold path exactly (regression guard).

**Verification commands (read-only host-diagnostics):** `docker_ps`,
`oh_mcp_status`, `journalctl_tail`, plus the new `chat_start_timings` command
added in M5. (Add the command to `openhands/server/host_diagnostics/dispatch.py`
in the overlay — AGENTS.md notes new diagnostics are a code change there.)

## 9. Rollout / deploy

- All server changes go in the overlay under `.pockethands-patches/v0/...` and
  are baked into a new image via the runbook rebuild flow
  (`POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5). **Never edit backend Python on the
  Mac** (AGENTS.md rule #1) — Ralph does server work on WSL.
- Ship with `WARM_POOL_SIZE=2`, `REPO_OBJECT_CACHE_ENABLED=0`. Watch
  `journalctl_tail` + `docker_ps` for leaked containers after a day.
- If anything regresses isolation or leaks containers, set `WARM_POOL_SIZE=0`
  (instant rollback to cold path) and investigate.

## 10. Risks & mitigations

- **Isolation leak via pool reuse** → claim is one-way; no claimed container
  ever re-enters the pool; M0 verification + isolation tests gate the merge.
- **Container leak / disk pressure** → TTL eviction (`evict_stale`),
  `pause_old_sandboxes` respected, `df_h`/`disk_usage` diagnostics watched.
- **Stale image in pool after deploy** → `evict_stale` also evicts pool
  containers whose image tag != current default spec; top-up recreates on the
  new image.
- **Pool exhaustion under load** → `claim()` returns `None` and the caller
  falls back to cold create; correctness preserved, just slower for that chat.
- **Repo cache exposing private objects** → cache OFF by default; only enabled
  after explicit isolation review; never stores working trees or creds.

## 11. Out of scope / follow-ups

- Cross-host pool / horizontal scale (single WSL host for now).
- Predictive pre-warming based on user activity patterns.
- Per-repo dedicated warm sandboxes (only the generic pool + resume here).

---

## 12. Ralph-Mode Chat UI Theming (Deliverable B)

### 12.1 Summary & intent

When a conversation's composer mode is **Ralph** (the autonomous Ralph Wiggum
loop), the chat page must make that obvious at a glance by switching the whole
page from the default neutral/white outlines to **Ralph's orange brand
colour** — outlines, text accents, button borders, the text-field outline,
the mode toggle, etc. Agent mode is unchanged (default deep-purple-seeded
theme).

The user's exact ask (verbatim intent):

- Make it **more obvious in the chat that Ralph mode is activated**.
- Change everything on the page from **white outline → orange outline**
  (Ralph's theme colour). Just the **outline / text / font of the buttons and
  text**, etc. — i.e. a *recolour*, not a layout/structure change.
- Update the **blank-chat placeholder** so it reads as Ralph mode (distinct
  from the empty agent-mode message).
- **Once there is text/prompts in the chat**, the ONLY differentiation should
  be the orange colour (text + outlines etc.). That is fine — no extra Ralph
  chrome on populated chats beyond the colour + the existing Ralph strip.

This is a **client-only** change. No server overlay, no new endpoints.

### 12.2 Ground truth — the real code (read BEFORE changing)

> Verified against the live Flutter tree on 2026-06-01. Paths absolute under
> `pockethands/lib/`.

- **Mode state (source of truth):**
  `features/conversations/composer_mode.dart`
  - `enum ComposerMode { agent, ralph }` (`:28`).
  - `composerModeControllerProvider(conversationId)` family provider (`:194`)
    — read this anywhere to detect Ralph mode:
    `ref.watch(composerModeControllerProvider(id)) == ComposerMode.ralph`.
  - Persisted device-local via `shared_preferences`; default `agent`.
- **Chat screen + composer:** `features/conversations/chat_screen.dart`
  (~3300 lines — the whole conversation screen + composer live here).
  - `ChatScreen` Scaffold + AppBar at `:492-513`; AppBar `actions` host
    `ComposerModeToggle` (`:510`) and `ModelBadge` (`:512`).
  - `_ComposerState.build` composer container at `:1353` / `:1818`.
  - **The only `OutlineInputBorder()` on the page** is the composer text
    field at `:1945` — it has NO explicit borderSide, so it derives its
    colour from `Theme.of(context).colorScheme.outline`. **This means a
    theme override recolours it to orange with zero per-widget edits.**
  - Send button `composer-send-button` at `:2014`.
  - `RalphComposerStatusStrip` is already mounted ONLY in Ralph mode at
    `:1830-1833` (def in
    `features/conversations/ralph_composer_status_strip.dart:49`).
  - `_RalphDraftingBubble` "Drafting a plan…" at `:1305`.
  - **Empty-state widget `_ChatEmpty` at `:2444`, used at `:581`.** It is a
    `const` widget with NO `conversationId` / NO mode awareness. Its strings:
    icon `Icons.chat_bubble_outline` (`:2454`), title `'No messages yet'`
    (`:2457`), body
    `'Waiting for the agent. New events will appear here automatically.'`
    (`:2462`). There is **no** Ralph variant today.
- **Mode toggle widget:** `features/conversations/composer_mode_toggle.dart`
  - `ComposerModeToggle` `SegmentedButton<ComposerMode>` (`:53`), key
    `ValueKey('composer-mode-toggle')` (`:50`); labels Agent/Ralph,
    icons `chat_bubble_outline` / `autorenew`.
- **Global theme:** `app.dart:679-690` — `ThemeData(useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple))` for both
  light and dark; app is dark-by-default.
- **There is NO existing Ralph/orange brand colour constant.** Searched
  `0xFF…`, `Colors.orange`, `amber`, `brand`, `ralphColor`. The only branded
  hex is GitLab orange `Color(0xFFFC6D26)` (unrelated). Orange/amber appear
  ad-hoc for status chips only (e.g. `ralph_progress_screen.dart:575`
  `Colors.orange.shade800`). So a reusable Ralph colour token must be CREATED.

### 12.3 Goals / non-goals (Deliverable B)

**Goals**

- **B-G1:** In Ralph mode, the chat page's outlines, the composer text-field
  outline, the mode toggle, button borders, and accent text read **orange**
  (Ralph brand). In Agent mode, the page is visually unchanged.
- **B-G2:** The empty chat shows a **Ralph-specific placeholder** (icon +
  title + body) when mode == ralph, and the existing agent placeholder
  otherwise.
- **B-G3:** On a **populated** chat (≥1 message/event), the ONLY Ralph-mode
  differentiation is the orange colour + the already-existing Ralph strip /
  drafting bubble — no new structural chrome.
- **B-G4:** Switching the toggle Agent⇄Ralph live re-themes the page
  immediately (no navigation/rebuild churn, no flicker).

**Non-goals**

- No change to send/synthesize behaviour, routing, or the Ralph loop itself.
- No app-wide theme change — the orange is **scoped to the chat subtree** when
  that conversation is in Ralph mode. Other screens stay deep-purple.
- No layout/spacing/structure changes — colour + the one new placeholder only.

### 12.4 Implementation approach (the clean hook)

Because every relevant widget on the chat page already derives its colour from
`Theme.of(context).colorScheme` (the text-field outline at `:1945`, the
`SegmentedButton`, the empty-state via `scheme.onSurfaceVariant`), the right
implementation is a **scoped `Theme` override around the chat subtree** — NOT
hand-colouring each widget. This satisfies "white outline → orange outline"
across the page in one place and auto-covers any future widget that reads the
scheme.

**B-T1 — Add a Ralph brand colour token.**
Create a small brand-colour source of truth (new file
`features/conversations/ralph_theme.dart`, or extend an existing core colours
file if one is introduced). Define:

```dart
/// Ralph Wiggum loop brand colour (orange). Single source of truth — do not
/// hand-pick orange shades elsewhere on the chat page.
const Color kRalphOrange = Color(0xFFFB8C00); // Material orange 600-ish
```

Pick the exact shade to read well on the **dark** default theme (the app is
dark-by-default). `0xFFFB8C00` / `Colors.orange.shade700/800` are good
candidates; final value chosen during implementation against the live dark
background. Document the chosen hex in the file.

**B-T2 — Build a Ralph-seeded ColorScheme + ThemeData.**
Provide a helper that takes the current `Theme.of(context)` and returns a copy
whose `colorScheme` is orange-seeded so `outline`, `primary`, and the accent
roles become orange, while preserving the current brightness (dark/light):

```dart
ThemeData ralphChatTheme(ThemeData base) {
  final scheme = ColorScheme.fromSeed(
    seedColor: kRalphOrange,
    brightness: base.brightness,
  ).copyWith(
    // Force the outline role explicitly so the composer's OutlineInputBorder
    // and any BorderSide-less outlines render orange, not a muted seed tone.
    outline: kRalphOrange,
  );
  return base.copyWith(colorScheme: scheme);
}
```

Implementation note: verify on-device that the seed actually pushes
`colorScheme.outline` orange enough; if Material's tonal palette mutes it, set
`outline` (and optionally `outlineVariant`) explicitly as above so the
text-field outline at `chat_screen.dart:1945` and the toggle borders read
clearly orange. Accent **text** that today uses `scheme.primary` will also
turn orange — that satisfies "orange text" for free.

**B-T3 — Wrap the chat subtree in the override when mode == ralph.**
In `ChatScreen.build` (`chat_screen.dart:~492`), watch the mode and wrap the
`Scaffold` (or its body + appBar) so the whole page re-themes in Ralph mode:

```dart
final isRalph =
    ref.watch(composerModeControllerProvider(conversationId)) ==
        ComposerMode.ralph;
final scaffold = Scaffold(/* existing tree unchanged */);
return isRalph
    ? Theme(data: ralphChatTheme(Theme.of(context)), child: scaffold)
    : scaffold;
```

Because the provider is watched, toggling Agent⇄Ralph re-themes instantly
(B-G4). Keep the existing `ComposerModeToggle` inside the themed subtree so it
also turns orange in Ralph mode (a clear "you are in Ralph mode" signal).

**B-T4 — Ralph-specific empty-state placeholder.**
`_ChatEmpty` (`chat_screen.dart:2444`) is currently `const` and mode-blind.
Make it mode-aware (pass a `bool isRalph` or the `ComposerMode` into it from
the `:581` call site, where the conversationId/mode is already in scope):

- **Agent mode (unchanged):** icon `Icons.chat_bubble_outline`, title
  `'No messages yet'`, body
  `'Waiting for the agent. New events will appear here automatically.'`.
- **Ralph mode (new):** a placeholder that reads as Ralph. Suggested copy
  (final wording at implementation):
  - icon: `Icons.autorenew` (matches the toggle's Ralph icon) tinted
    `kRalphOrange`.
  - title: `'Ralph mode'`.
  - body: `'Describe a goal and Ralph will plan it into a PRD and build it '
    'autonomously. Your prompts and Ralph's progress will appear here.'`
- The placeholder inherits the orange theme from B-T3, so its icon/accents are
  orange automatically; only the **strings + icon glyph** need to branch.

**B-T5 — Populated-chat invariant.**
Do NOT add any new Ralph-only widgets to the populated message list. On a chat
with ≥1 event, Ralph differentiation = (a) the orange theme from B-T3, plus
(b) the already-existing `RalphComposerStatusStrip` (`:1830`) and
`_RalphDraftingBubble` (`:1305`). This satisfies B-G3 explicitly: "once there
is text in it, the only differentiation should be the orange colour."

### 12.5 Tests (Deliverable B)

Existing tests that MUST stay green (they pin the mode plumbing — do not
break them):
`test/features/conversations/composer_mode_test.dart`,
`composer_mode_toggle_test.dart`, `composer_send_mode_test.dart`,
`ralph_send_mode_strip_test.dart`.

New widget tests (add under `test/features/conversations/`):

- **B-Test-1 (theme switch):** pump `ChatScreen` for a conversation; set mode
  = ralph via the controller; assert the effective
  `Theme.of(context).colorScheme.outline` (and `primary`) equals
  `kRalphOrange` (or is materially orange), and that in agent mode it equals
  the default deep-purple-seeded outline. Assert toggling re-themes without
  throwing.
- **B-Test-2 (empty state):** with an empty backlog + mode == ralph, assert
  the Ralph placeholder strings/icon render (`'Ralph mode'` title, autorenew
  icon); with mode == agent assert the original `'No messages yet'` +
  `chat_bubble_outline`.
- **B-Test-3 (populated invariant):** with ≥1 message + mode == ralph, assert
  NO new Ralph-only structural widget appears beyond the existing
  `RalphComposerStatusStrip` / `_RalphDraftingBubble`, and that the text-field
  outline is orange. (Guards B-G3.)
- **B-Test-4 (no agent-mode regression):** snapshot/assert that in agent mode
  the composer `OutlineInputBorder`, toggle, and empty-state are visually
  identical to pre-change (colour derives from the unchanged default theme).

`flutter analyze` clean; `flutter test test/features/conversations/` green.

### 12.6 Acceptance criteria (Deliverable B)

- [ ] **B-AC1:** In Ralph mode, the chat page outlines (incl. the composer
  text-field outline at `chat_screen.dart:1945`), the mode toggle, and accent
  text render orange (`kRalphOrange`). Agent mode visually unchanged.
- [ ] **B-AC2:** A single Ralph brand colour token (`kRalphOrange`) is the
  sole source of truth; no ad-hoc orange shades added to the chat page.
- [ ] **B-AC3:** The orange theme is scoped to the chat subtree of a
  Ralph-mode conversation only — no other screen changes colour.
- [ ] **B-AC4:** Empty chat shows the Ralph placeholder (distinct icon +
  title + body) in Ralph mode, and the original agent placeholder otherwise.
- [ ] **B-AC5:** On a populated chat, the only Ralph differentiation is the
  orange colour + the pre-existing Ralph strip/drafting bubble (no new chrome).
- [ ] **B-AC6:** Toggling Agent⇄Ralph live re-themes instantly with no flicker
  or navigation churn; all existing composer-mode tests stay green.
- [ ] **B-AC7:** `flutter analyze` clean + new B-Test-1..4 green.

### 12.7 Milestone & rollout (Deliverable B)

- **M-B1 (single milestone):** B-T1..B-T5 + B-Test-1..4. Ships independently
  of the warm-sandbox milestones (M0–M5). No flag needed — it is a pure visual
  change gated by the existing per-conversation `ComposerMode` the user
  already controls via the toggle. If the orange ever needs disabling, the
  user simply switches the conversation back to Agent mode.
- **Ordering:** Deliverable B has **no dependency** on Deliverable A and can be
  the first thing this PRD's loop completes (small, self-contained, high user
  visibility). Recommend doing B first, then A.

### 12.8 Guardrails for the implementing loop (do not regress recent fixes)

> Added because this PRD was authored before, and now ships after, two P0
> new-chat fixes (the 2026-06-01 stream-start work). The implementing loop
> MUST NOT regress them while touching the chat/new-chat surface:

- **Do NOT** alter the new-chat stream parser
  `features/conversations/new_chat/app_conversation_start_task.dart`. It was
  just fixed (2026-06-01) to read the conversation id from
  **`app_conversation_id`** (NOT the task `id`). Re-introducing `id` as a
  conversation-id fallback re-breaks every new chat ("Server closed the stream
  before the sandbox was ready"). Its regression tests in
  `test/new_chat_screen_test.dart` must stay green.
- **Do NOT** remove/repurpose the SSE heartbeat + `GeneratorExit`
  close-logging in the server overlay
  `live_status_app_conversation_service.py` (deployed as image
  `e3d9abf-patches-v38`). Deliverable B is client-only and should not touch
  server overlays at all.
- The ground-truth line numbers in §12.2 were captured 2026-06-01; if they
  have drifted, **re-locate by symbol** (`_ChatEmpty`, `OutlineInputBorder`,
  `composerModeControllerProvider`, `ComposerModeToggle`) rather than trusting
  the line numbers blindly.
