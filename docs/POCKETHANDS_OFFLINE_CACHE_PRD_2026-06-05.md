---
tags: [project-doc, openhandapp, gocode, offline, cache, local-first, prd, architecture]
date: 2026-06-05
status: planned
issue: "GOCODE UX #14 — Offline caching / local-first architecture"
supersedes_note: "Expands issue #14 from docs/GOCODE_UX_FIX_BATCH_2026-06-04.md (which deferred it as 'the biggest architectural item, separate sub-PRD')."
---

# PocketHands — Offline Cache / Local-First Sub-PRD

> **Origin.** This is the dedicated sub-PRD for **issue #14** of the 2026-06-04
> GoCode UX batch. That batch deliberately scoped #14 OUT ("the biggest
> architectural item — will be broken into sub-PRDs when we reach it") and
> shipped only a partial slice: a silent home auto-refresh every 2 min +
> on-resume (commit `6dc886a`). **No on-device data cache exists yet.** This
> document is the plan to build one.
>
> **Author convention.** Written for execution either by a human one-task-at-a-
> time OR as a Ralph loop. Each task (T-C1 … T-Cn) is independently shippable,
> has a verification step, and is ordered so the app is never left broken.

---

## 1. Problem statement (verbatim user ask, distilled)

The app must **launch and be usable offline** (after at least one successful
online launch):

1. Open in airplane mode → **read old chats**, view settings, browse projects,
   navigate between pages — all from a **local cache**, instantly.
2. The top-left status dot shows **RED when offline** (today it's an HTTP ping;
   it needs to also reflect true device connectivity).
3. **Everything** cached: projects, chats, chat prompts+responses (events),
   settings, LLM profiles/models.
4. **Queue prompts while offline** → they flush to the server the moment
   connectivity returns (even briefly). Heavy lifting stays on the WSL server;
   the phone just needs the prompt to *land*.
5. Navigation must feel **snappy** — cache hydrate is the perf win, not just the
   offline win.

---

## 2. Current architecture — ground truth (audited 2026-06-05)

This is the *as-is* the PRD must work with. Sources are real file:line refs from
the data-layer audit.

- **Every server read is a thin read-through to Dio — there is NO cache layer.**
  Data providers are `FutureProvider.autoDispose.family` → `*_service.dart` →
  `authenticatedDioProvider` (`lib/core/api/api_client.dart:132`, JWT attached
  via `AuthInterceptor` `lib/core/api/auth_interceptor.dart:98`). `autoDispose`
  means results are dropped when a screen pops — nothing survives even in-session.
- **Local persistence today = `shared_preferences` (2.5.5) + `flutter_secure_storage`
  (9.2.4) ONLY.** No drift/isar/hive/sqflite/objectbox/connectivity_plus anywhere.
  `path_provider` (2.1.5) is transitive only. `shared_preferences` holds tiny
  flags (composer drafts, last-used model, theme, onboarding). JWTs/accounts live
  in secure storage (`lib/core/auth/account_store.dart`).
- **Pending-message queue is server-durable, NOT locally durable.** The on-screen
  queue is in-memory (`ChatEventsState.pending`, a `StateNotifier` in
  `lib/features/conversations/chat_screen.dart:123`), mirrored to the server's
  `/api/v1/conversations/{id}/pending-messages` DB (max 10/conv). On cold restart
  the local mirror is gone and re-derived from the server. **Nothing buffers a
  POST locally** — offline enqueue is net-new.
- **Status dot ≠ connectivity.** `ServerStatusController`
  (`lib/features/home/home_screen.dart:62/99`) does an HTTP `pingServer` probe
  every 30s. Green "Online" = "the server answered an HTTP ping in the last 30s",
  conflating device-offline / Tailscale-down / server-down. There is NO OS-level
  network detection.
- **Serialization is asymmetric.** Settings models (`ProjectSettings`,
  `NotifySettings`, …) already have full `toJson`/`fromJson`. But the four core
  list/chat models you'd cache — `AppConversation`
  (`lib/features/projects/app_conversation.dart:20`), `Repository`
  (`lib/features/projects/repository.dart:17`), `ConversationEvent`
  (`lib/features/conversations/event.dart:51`), `LlmProfile`
  (`lib/features/conversations/profiles_service.dart:62`) — are **`fromJson`-only,
  NO `toJson`**. Adding `toJson` is a prerequisite.
- **Bootstrap flow.** `main()` (`lib/main.dart:44`) → `runApp(ProviderScope(GoCodeApp))`;
  `GoCodeApp.initState` (`lib/app.dart:622`) fires bootstrap side-effects;
  `AuthController.build()` (`lib/core/auth/auth_controller.dart:38`) reads secure
  storage → whoami; **a `networkUnknown` failure KEEPS the stored account
  (`:78-83`)** — so an offline cold-start still resolves to "signed in", which is
  exactly the precondition for serving cached data. The go_router `redirect`
  (`lib/app.dart:104`) gates Home vs onboarding.

### Hard constraints (must hold for every task)

- **Per-user isolation (AGENTS.md rule 3).** Any cache MUST be namespaced by the
  active account's `github:<id>` (pointer in `account_store.dart`). Two accounts
  on one device must NEVER read each other's cached chats/repos/settings.
- **No secrets in cache.** JWTs, OAuth tokens, API keys stay in secure storage —
  NEVER in the cache DB. Cache holds only already-rendered content the user is
  authorised to see while signed in.
- **Cross-platform build safety.** Note the `record_platform_interface` override
  + Linux-target caveat (`pubspec.yaml:121-131`): any native cache package needs
  vetting (see §4 dependency decision).

---

## 3. Goals & non-goals

### Goals (this PRD)
- **G1.** App launches offline (after ≥1 online launch) and shows real cached
  data — Home (recent chats + project count + projects list), a project's chat
  list, a chat's full transcript, all read-only Settings screens, LLM profiles.
- **G2.** Stale-while-revalidate everywhere: cached data renders **instantly**,
  then a background network fetch swaps in fresh data when it lands (no spinner
  if we have cache; no flash/flicker on swap).
- **G3.** A real **offline indicator**: the status dot reflects device
  connectivity (not just an HTTP ping), turning red offline.
- **G4.** **Offline prompt enqueue**: the user can compose + "send" a prompt
  with no network; it's buffered locally and auto-flushed to the server on
  reconnect, then behaves like a normal pending message.
- **G5.** **Per-user isolation** of the cache, verified empirically.
- **G6.** Snappy navigation as a side effect of G1/G2.

### Non-goals (explicitly OUT — separate future work)
- **N1.** Offline *editing* of settings (changing project defaults / rules while
  offline and syncing the mutation). Read-only offline first; write-back later.
- **N2.** Conflict resolution for settings edited on two devices offline.
- **N3.** Caching binary attachments (images/files) for offline view.
- **N4.** Full-text offline search across cached chats (we cache; rich search later).
- **N5.** Background sync while the app is killed (push-triggered prefetch).
- **N7.** Downloading repo *source files* — out of scope here. This PRD caches chats,
  project *metadata/list*, and settings (all projects' names stay visible offline). The
  actual on-device repo checkout (auto-prefetched on first chat for opened projects
  only, Wi-Fi-aware, foreground-only) lives in the Hybrid Local-EDIT PRD, **T-H8**.
- **N6.** Caching the *live* event stream while a chat is actively running
  offline — you can READ the last-known transcript, but you can't watch a run
  progress with no network (the run is server-side).

---

## 4. Architecture decision

### 4.1 Storage engine — **decision: `drift` (SQLite, via `drift` + `sqlite3_flutter_libs`)**

Evaluated three options:

| Option | Pros | Cons | Verdict |
|---|---|---|---|
| **JSON blobs in `shared_preferences`** | Zero new native dep; trivial | No queries, no indexes, whole-list rewrites, 1–2 MB practical ceiling, slow for 100+ chats × N events | ❌ Won't scale to "cache everything" |
| **`hive` / `isar`** | Fast, Dart-friendly | isar maintenance uncertainty; hive_ce migration churn; both native | ⚠️ Viable but riskier long-term |
| **`drift` (SQLite)** | Real SQL (indexes, queries, pagination), battle-tested, reactive streams that pair perfectly with Riverpod, typed schema + migrations, `sqlite3_flutter_libs` ships the native lib for iOS/Android | New native dep (vet against the Linux/record caveat) | ✅ **Chosen** |

**Why drift specifically:** the cache is relational (accounts → conversations →
events; accounts → repositories; accounts → profiles/settings), needs indexed
lookups (by `selected_repository`, by `conversation_id`, by `updated_at`), needs
pagination, and benefits from drift's reactive `watch()` queries (a cache write
auto-rebuilds the UI). Migrations are first-class, which matters because the
schema WILL evolve. The native lib is bundled by `sqlite3_flutter_libs` for the
two platforms we ship (iOS/Android); we are NOT shipping Linux, so the
`pubspec.yaml` Linux caveat doesn't bite — **but T-C1 must prove the
debug+release build still compiles on both before anything else lands.**

### 4.2 Cache pattern — **stale-while-revalidate at the provider layer**

We do NOT insert a Dio HTTP-cache interceptor (transport-level caching is opaque
to the typed models and can't power offline-first UI states cleanly). Instead,
each cached domain gets a small **repository** that:

1. On read: emit cached rows immediately (if any) as `AsyncData`, kick a network
   fetch, write fresh rows to drift, let drift's reactive query push the update.
2. On network failure while offline: keep serving cache, surface offline state.
3. Writes are namespaced by active `accountId`.

The existing `autoDispose.family` providers are refactored to read through their
repository instead of calling the service directly. The service classes
(`*_service.dart`) stay as the network transport; the repository owns
cache+network orchestration.

### 4.3 Layering (target)

```
 UI (screens)
   │  watches
 Riverpod provider  ── unchanged public shape (AsyncValue<…>)
   │  reads through
 Repository  ──────────────┐  stale-while-revalidate, account-namespaced
   │                       │
 drift DAO (cache)     *_service.dart (Dio network)
   │                       │
 SQLite file            authenticatedDioProvider
 (per-device, multi-account rows)
```

### 4.4 Cache schema (drift tables — initial)

All content tables carry an `account_id TEXT NOT NULL` column (= `github:<id>`)
and are always queried with `WHERE account_id = ?`. `cached_at` drives TTL/eviction.

- **`cache_conversations`** — `(account_id, id PK, selected_repository, title,
  status, sandbox_id, last_updated_at, raw_json, cached_at)`. `raw_json` = the
  full `AppConversation.toJson()` (forward-compat: new fields survive without a
  migration). Index: `(account_id, last_updated_at DESC)`,
  `(account_id, selected_repository)`.
- **`cache_repositories`** — `(account_id, git_provider, full_name, is_private,
  description, raw_json, cached_at)`, PK `(account_id, git_provider, full_name)`
  — matches the cross-provider identity fix from the pagination work. Index
  `(account_id)`.
- **`cache_events`** — `(account_id, conversation_id, event_id PK, seq,
  raw_json, cached_at)`. Index `(account_id, conversation_id, seq)`. Holds the
  chat transcript (prompts + responses) for offline read.
- **`cache_profiles`** — `(account_id, name PK, raw_json, cached_at)` + a tiny
  `cache_active_profile (account_id PK, name)`.
- **`cache_settings`** — `(account_id, key PK, raw_json, cached_at)` where `key`
  ∈ {`project:<repo>`, `notify:<repo|global>`, `global_project_settings`,
  `system_prompt`, `rules_global`, `mcp_global`}. Settings models already
  round-trip, so this is a generic blob store.
- **`outbox_prompts`** — the offline queue (see §4.6):
  `(id PK autoincr, account_id, conversation_id, body, attachments_json,
  created_at, attempts, last_error)`.
- **`cache_meta`** — `(account_id, scope PK, last_full_sync_at)` for "when did we
  last fully refresh Home" diagnostics.

> **TTL / eviction.** Cache is best-effort, not a system of record. Default TTL
> 7 days for content; an LRU cap of ~2000 conversations + ~20k events per account
> (evict oldest `cached_at`). On sign-out of an account, that account's rows are
> wiped (T-C9). The DB file itself is unencrypted (no secrets stored) but lives in
> app-private storage.

### 4.5 Connectivity / offline detection — **add `connectivity_plus`**

- Add `connectivity_plus` and a `ConnectivityController` (StateNotifier) exposing
  `online | offline`. **Combine** it with the existing `ServerStatusController`:
  - `offline` device → dot RED, "Offline", providers serve cache-only (skip
    network), composer enters offline-enqueue mode.
  - `online` device but `ServerStatusController == unreachable` → dot AMBER,
    "Server unreachable" (Tailscale/server down) — distinct from device-offline.
  - `online` + `reachable` → dot GREEN "Online".
- Wire the combined signal into `ServerStatusPill` (`home_screen.dart:288`) so the
  existing widget gains a third state rather than adding a new one.

### 4.6 Offline prompt enqueue — **the `outbox`**

When the user "sends" while offline (or the send fails with a network error):

1. Write the prompt to `outbox_prompts` (account+conversation scoped) and show it
   immediately in the chat's pending list with a distinct "⤴ queued offline" chip.
2. An `OutboxFlusher` watches connectivity. On `→ online` transition (and on app
   start), it drains the outbox **oldest-first**, POSTing each via the existing
   `SendMessageService` / `PendingMessagesService`. On success, delete the row;
   on failure, bump `attempts` + store `last_error`, keep it queued (capped retry,
   exponential backoff).
3. Once flushed, the message converts to a normal server-side pending/sent message
   and the existing reconciliation (`chat_screen.dart:577`) takes over.
4. Per-conversation server cap is 10; the outbox respects it (don't flush an 11th
   until room frees). Outbox itself caps at e.g. 50/account to bound storage.

> This reuses the existing send + pending-message plumbing; the outbox is purely
> the *buffer-while-offline* layer that doesn't exist today.

---

## 5. Task breakdown (ordered, each independently shippable)

> Ordering principle: foundations first (deps + DB + serialization), then cache
> ONE domain end-to-end as a vertical slice (projects — smallest blast radius),
> prove the pattern, then fan out to the others, then connectivity + outbox last.
> **The app must build + pass tests after every task.** Commit after each.

### T-C1 — Add drift + connectivity deps; prove build on iOS+Android
- Add `drift`, `drift_flutter` (or `sqlite3_flutter_libs` + `drift`),
  `connectivity_plus`, and (already transitive) make `path_provider` a direct dep.
- Create an empty `AppDatabase` (drift) with a `cache_meta` table only, opened on
  a `path_provider` app-support path.
- **Verify:** `flutter build apk --debug` AND `flutter build ios --no-codesign`
  (or `--simulator`) both succeed. `flutter analyze` clean. This is the
  build-safety gate — if a native dep breaks the build, we find out NOW with an
  empty DB, not after writing 6 tables.

### T-C2 — Add `toJson` to the four cache models
- Add `toJson` (round-tripping `fromJson`) to `AppConversation`, `Repository`,
  `ConversationEvent`, `LlmProfile`. Keep them lossless: prefer storing/echoing a
  `raw`/`rawJson` map so unknown server fields survive (forward-compat).
- **Verify:** unit tests asserting `fromJson(toJson(x)) == x` for representative
  fixtures incl. optional/missing fields. No behavior change to existing decode.

### T-C3 — Account-namespaced cache key + DB plumbing
- Add an `activeAccountIdProvider` helper (derive `github:<id>` from
  `account_store.dart`'s active account) and a `cacheScopeProvider` that all
  repositories use for the `account_id` column.
- Add the drift tables from §4.4 (conversations, repositories, events, profiles,
  settings, outbox) + DAOs with `WHERE account_id = ?` baked in.
- **Verify:** DAO unit tests (drift in-memory) prove rows written under
  account A are invisible to a query scoped to account B. THIS is the isolation
  guard (AGENTS.md rule 3) — make it a red-on-leak test.

### T-C4 — Projects vertical slice (cache + stale-while-revalidate)
- Introduce `RepositoriesRepository`: on read → emit cached repos, fetch fresh
  (the now-paginated `searchAllLinkedProviders`), upsert to `cache_repositories`,
  let drift `watch()` push the update. De-dup identity = `(git_provider, full_name)`
  (matches the pagination fix).
- Refactor `gitRepositoriesAllProvidersSearchProvider` +
  `gitRepositoriesSearchProvider` to read through the repository.
- **Verify:** widget test — first launch (empty cache) shows spinner→data; second
  launch with network stubbed OFFLINE shows the cached projects + correct count
  (the "131 projects" path works offline). Home greeting count reads from cache.

### T-C5 — Conversations (chat list) cache
- `ConversationsRepository`, same SWR pattern, keyed by `(account_id, id)` and
  by `selected_repository` for the per-project list. Refactor
  `appConversationsSearchProvider` to read through it.
- Cache the Home "recent chats" query AND the per-project chat list.
- **Verify:** offline launch shows the last-known recent chats on Home and the
  project's chat list, ordered by `last_updated_at`. Online launch revalidates
  silently (no flicker — reuse the `valueOrNull`/`hasValue` swap already proven in
  `6dc886a`).

### T-C6 — Chat transcript (events) cache
- `EventsRepository` caches `ConversationEvent`s per conversation
  (`cache_events`, ordered by `seq`). On opening a chat offline, hydrate the full
  last-known transcript (prompts + AI responses) so the user can read where they
  left off. The 2s poll (`chatEventsPollIntervalProvider`) only runs when online.
- **Verify:** offline open of a previously-viewed chat shows the complete cached
  transcript incl. the last AI message. Online open hydrates from cache instantly,
  then the poll appends any new events.

### T-C7 — Settings + profiles cache (read-only offline)
- `SettingsCacheRepository` (generic blob store, §4.4 `cache_settings`) for
  project settings, notify settings, global project settings, system prompt,
  global rules, MCP list; `ProfilesRepository` for LLM profiles + active profile.
- Refactor the respective controllers/providers to hydrate from cache first.
- **Verify:** offline, every read-only Settings screen renders its last-known
  values (NO write path yet — see N1; offline edits are disabled with a clear
  "reconnect to change" affordance).

### T-C8 — Connectivity signal + tri-state status dot
- Add `connectivity_plus` + `ConnectivityController`; combine with
  `ServerStatusController` into a single derived state
  (`online-reachable | online-unreachable | offline`). Wire into `ServerStatusPill`
  (`home_screen.dart:288`) as a tri-state (GREEN / AMBER / RED).
- When `offline`, repositories serve cache-only (skip the network fetch entirely
  to avoid timeouts/jank).
- **Verify:** toggle airplane mode (or stub connectivity) → dot turns RED within a
  second; data still renders from cache; turning network back → dot GREEN +
  silent revalidate. Unit test the tri-state derivation truth table.

### T-C9 — Offline prompt outbox + flusher
- Implement `outbox_prompts` writes from the composer when offline / on network
  send-failure; show a "queued offline" chip in the pending list. Implement
  `OutboxFlusher` (drains oldest-first on `→online` + on app start, backoff on
  failure, respects the server's 10/conv cap).
- **Verify:** compose+send offline → message shows queued; restore network →
  flusher POSTs it → it converts to a normal pending/sent message and the chip
  clears. Test: outbox survives an app restart (durable). Test: a flush failure
  re-queues with `attempts++` and doesn't duplicate on the next drain.

### T-C10 — Sign-out + account-switch cache wipe; eviction
- On account sign-out, delete that `account_id`'s rows from every cache table +
  outbox. On account switch, the active scope changes so the other account's rows
  are simply never queried (already guaranteed by T-C3), but verify no leakage.
- Implement TTL (7d) + LRU caps (§4.4) eviction, run opportunistically on launch.
- **Verify:** sign out → re-launch offline → onboarding (no stale cached chats
  visible). Two-account isolation test passes end-to-end on a real device (ADB),
  per AGENTS.md rule 3 and the multi-user gate.

### T-C11 — Bootstrap hydrate + perf pass
- Warm the most-used caches (recent chats, projects, active profile) during
  `GoCodeApp.initState` / right after `AuthController` resolves, so Home paints
  from cache on the very first frame after splash.
- **Verify:** cold-launch-to-interactive Home is visibly faster (measure with a
  simple stopwatch/log); navigation between Home↔Projects↔a chat is instant on a
  warm cache. No spinners when cache is present.

---

## 6. Testing strategy

- **Unit (drift in-memory):** every DAO tested with an in-memory `AppDatabase`;
  account-isolation tests are mandatory and gate the build.
- **Serialization round-trip:** `fromJson(toJson(x)) == x` for all four new
  `toJson`s incl. missing/optional fields and unknown-field survival.
- **Repository SWR:** with a fake service, assert: (a) cache emits first, (b)
  network result is written + re-emitted, (c) offline → cache-only, no throw.
- **Outbox:** durability across restart, oldest-first drain, backoff on failure,
  no duplicate flush, 10/conv cap respected.
- **Widget:** offline launch renders cached Home/Projects/chat; online launch
  revalidates without flicker.
- **On-device (ADB, login preserved — same protocol as the rest of this batch):**
  airplane-mode launch shows real cached data + RED dot; reconnect flushes the
  outbox; two-account isolation verified. **Do NOT log out / uninstall / wipe
  app data on the test emulator** (project rule).

## 7. Risks & mitigations

- **R1 — native build breakage** (drift/sqlite3 lib vs the record/Linux caveat).
  → T-C1 is a pure build-gate before any feature code.
- **R2 — cache/server divergence** (user sees stale data). → SWR always
  revalidates when online; TTL bounds staleness; the existing 2-min home refresh
  stays.
- **R3 — per-user leakage** (the cardinal sin). → `account_id` on every row +
  `WHERE account_id=?` baked into DAOs + a red-on-leak isolation test + sign-out
  wipe. Never store another account's rows under the active scope.
- **R4 — outbox double-send / ordering** (a flushed prompt sent twice). →
  idempotent drain (delete-on-success inside the same txn), oldest-first, respect
  server pending cap, backoff.
- **R5 — DB growth** on a heavy user. → TTL + LRU eviction (T-C10), `raw_json`
  blobs kept lean.
- **R6 — secrets in cache.** → audited invariant: cache tables hold only
  rendered content; tokens stay in secure storage. A grep-gate in CI/test asserts
  no token-shaped keys land in the drift schema.

## 8. Rollout / sequencing notes

- Land T-C1…T-C3 (foundations) behind no user-visible change — pure plumbing.
- T-C4 (projects) is the first user-visible offline win and the pattern template;
  review it carefully before fanning out to T-C5…T-C7.
- T-C8 (connectivity dot) and T-C9 (outbox) are the "feels truly offline" pair —
  ship them together so the RED dot and the queue-offline UX arrive at once.
- T-C10/T-C11 (isolation wipe + perf) are the hardening close-out.
- **Ralph-readiness:** this file's tasks map 1:1 to tracker entries. If run via
  Ralph, keep the same guardrails as the current batch (ADB not Marionette, no
  logout/uninstall, client-only/Dart preference, commit per task, Sentinel after
  each, per-user isolation is a hard gate).

## 9. Definition of done

- [ ] Airplane-mode cold launch (post-first-online-launch) lands on Home with
      real cached recent chats, project count, and projects list — no error screen.
- [ ] Opening a previously-viewed chat offline shows its full transcript incl. the
      last AI message ("continue where I left off" — read-only).
- [ ] All read-only Settings screens + LLM profiles render offline.
- [ ] Status dot is RED offline, GREEN online (AMBER = server unreachable).
- [ ] A prompt composed offline is queued, survives an app restart, and auto-
      flushes to the server on reconnect, then behaves as a normal pending message.
- [ ] Two accounts on one device never see each other's cached data (ADB-verified).
- [ ] Sign-out wipes that account's cache; re-launch offline shows onboarding.
- [ ] Navigation is visibly snappier on a warm cache.
- [ ] `flutter analyze` clean; all unit/widget tests green; Sentinel pass; builds
      succeed on iOS + Android.

---

## 10. Out-of-PRD follow-ups (parking lot)
- Offline settings WRITE-back + conflict resolution (N1/N2).
- Offline attachment caching (N3).
- Offline full-text chat search (N4).
- Push-triggered background prefetch (N5).


