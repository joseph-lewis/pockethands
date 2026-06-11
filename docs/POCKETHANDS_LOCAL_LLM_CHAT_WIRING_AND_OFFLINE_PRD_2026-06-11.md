# PocketHands — Local-LLM Chat Wiring + Offline Continuation (PRD)

**Date:** 2026-06-11
**Owner loop:** Homer (autonomous, parallel worktree)
**Builds on (DO NOT re-spec — extend):**
- `docs/POCKETHANDS_OFFLINE_ASK_LOCAL_MODEL_PRD_2026-06-05.md` (T-L1…T-L8 foundation — mostly BUILT)
- `docs/POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md` (drift cache + connectivity — mostly BUILT)
- `docs/POCKETHANDS_HYBRID_LOCAL_EDIT_MODE_PRD_2026-06-05.md` (write lane — separate, out of scope here)
- `docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md` (prompt layers)

---

## §0. Why this PRD exists (the gap)

The on-device local-LLM stack is **~80% built but DORMANT** — it is unit/widget-tested
but **not wired into the live chat send path**. Two deep-dives (2026-06-11) confirmed:

**What already EXISTS and works** (do NOT rebuild):
- `pockethands/lib/features/local_models/` — model **catalog** (`model_catalog.dart` +
  `assets/local_models/catalog.json`), **downloader** with resume/sha256
  (`model_manager_service.dart`), **device-capability gate** (`device_capability.dart`),
  **Model Manager screen** (wired into routes), **read-only tool registry**
  (`read_only_tools.dart`), **bounded `LocalAskAgent`** (`local_ask_agent.dart`),
  **lane router** (`chat_routing.dart`: `resolveChatLane`/`applyProfileSelection`,
  `enum ChatLane { server, local }`), **unified picker** (`unified_model_picker.dart`),
  and **local-chat persistence** (`local_chat_repository.dart` → `local_conversations`
  + `local_events` drift tables, full transcript, `local:`-prefixed ids).
- `LlmProfile` already models `enum ProfileKind { server, local }` + `localModelId`
  (`profiles_service.dart`).
- The native engine driver `LlamaCppInferenceEngine` (`fcllama 0.0.3`) exists and is
  host-safe; the default wired impl is `UnavailableLocalInferenceEngine`.
- **Offline cache (drift, schemaVersion 6, account-scoped):** server chats persist FULL
  transcripts (`cache_conversations` + `cache_events`, write-through after each poll);
  `local:` chats persist FULL transcripts (`local_events`); projects/settings/profiles
  cached; connectivity dot (`connectivity_plus`); offline send **outbox**
  (`outbox_prompts`).

**What's MISSING (this PRD):**
1. **No capability gate provider** — `localModelEnabled` defaults `false`, no production
   `localModelEnabledProvider`, so `resolveChatLane` always returns `server`.
2. **Native engine not landed on device** — T-L5b2 (build + on-device GGUF smoke) open.
3. **Send path never routes local** — `chat_screen.dart::_send()` only goes to
   `agent`/`autopilot`; nothing calls `LocalAskAgent.ask()` or writes a local turn via
   `LocalChatRepository.appendTurn()`.
4. **In-chat model switch can't pick a local model** — `ModelBadge` lists ONLY server
   profiles via `switch_profile`; it doesn't use `UnifiedModelPicker` / downloaded models.
5. **Synced IDE chats aren't cached** — `external_ide_chat_screen.dart` fetches the
   transcript fresh from `/api/v1/ide-chats/{id}` every open → blank offline; no drift table.
6. **No offline/local new-chat path** — both new-chat entry points hard-require the
   server `stream-start` sandbox POST (`sandbox_warmup_controller.dart`); offline they fail.
7. **Continue-in-GoCode** routes through the server sandbox new-chat flow; it can't yet
   target a local model, and the seed isn't persisted.
8. Misc offline break points: model-badge profile fetch, branch picker, image sends,
   warm-on-open re-warm.

## §1. User intent (verbatim, distilled)

- Let me **select & use a local AI model inside ANY conversation** to continue with the
  conversation's context — resume, new, AND synced-from-IDE chats.
- Phone local models are weak: **compact everything** for them — a small dedicated local
  system prompt (so it knows its role), a **summary/compaction of the chat history**, and
  access to the **project files** so it can answer questions. Big context windows, tools,
  and the full server system prompt are irrelevant for local models — strip them.
- A **new chat** with a local model under a project needs NO history summary (it's fresh),
  but still needs the compact local system prompt + project files.
- Must work for **resume chats, new chats, and synced chats from external IDEs**.
- **"Continue in GoCode"** must let me **switch to a local LLM once inside the chat**.
- **Offline mode is a big feature** — continue/new/synced chats must resume with a local
  LLM while offline. Chats are saved to the on-device SQL DB, so this should be feasible.
  Also fix anything else that breaks offline in these flows. Must ALSO work online.

## §2. Scope decision — READ-ONLY "Ask" lane only

This PRD wires the **read-only Offline-Ask lane** (`LocalAskAgent` + `ReadOnlyToolRegistry`).
The write-capable `local_edit/` lane is a SEPARATE PRD and is **out of scope** here. A local
model in this PRD can READ project files + answer questions; it CANNOT modify/run/fetch.

## §3. Architecture decision — the local lane

```
User picks "Local: <model>" in-chat (ModelBadge → UnifiedModelPicker)
        │
        ▼
_send()  ── resolveChatLane(profile, localModelEnabled) ──► ChatLane.local
        │                                                        │
        │ ChatLane.server (today's path, unchanged)              ▼
        ▼                                          applyProfileSelection: dispose any
   server sandbox turn                             server sandbox boot for THIS chat
                                                                 │
                                                                 ▼
                              LocalAskAgent(engine: LlamaCppInferenceEngine,
                                            tools: ReadOnlyToolRegistry(projectRoot),
                                            systemPrompt: compactLocalPrompt(...),
                                            context: compactedHistory + projectFiles)
                                                                 │
                                                                 ▼
                              append user + assistant turns via LocalChatRepository.appendTurn()
                              (drift local_events) → ChatScreen renders from local hydrate
```

Key principles:
- **Local lane is fully client-side.** No server call, no sandbox, no server system prompt.
  Works identically online and offline (offline just means the server lane isn't available).
- **Compaction is mandatory** for local models (weak context). Build a small prompt =
  `compact local system prompt` + `compacted chat-history summary (resume/synced only)` +
  `relevant project file slices`. NEW local chats skip the history summary.
- **Persistence:** local turns are written to `local_events` (already the storage), so a
  local chat survives app restarts and shows in the list with an "On-device" chip.
- **A server-backed chat can be CONTINUED locally:** when the user switches a server chat to
  a local model, we do NOT convert it to a `local:` id; instead we run the local agent against
  the *cached* transcript (`cache_events`) + compacted summary, and append local turns. Decide
  + document the storage seam (see D3.4) — either mirror into `local_events` under the same
  logical chat, or extend the local repo to accept a server-origin transcript. Keep it simple
  and isolation-safe; do not lose the user's ability to switch BACK to the server model online.

---

## §4. DELIVERABLE 1 — Land the capability gate + native engine (make local REAL)

### D1.1 Production capability provider
Add `localModelEnabledProvider` (Riverpod) = `deviceSupportsLocalModels (device_capability.dart)`
AND `at least one local model is downloaded (local_models table)` AND platform is iOS/Android.
Host/test → `false`. This is the single source `resolveChatLane` + the picker consult.
- **AC-D1.1:** unit tests: provider true only when device-capable + a model present + mobile;
  false on host/desktop/no-model. `flutter analyze` clean.

### D1.2 Land the native engine (T-L5b2 from the source PRD)
Make `LlamaCppInferenceEngine` actually run on a real device: load a downloaded GGUF via
`fcllama`, `initContext`, run a **single-token smoke** + a short completion, render the chat
template. Keep it host-safe (no native compile in `flutter test`). Wire it as the engine when
`localModelEnabled`; keep `UnavailableLocalInferenceEngine` as the host/default.
- **AC-D1.2:** on a real device (operator-run smoke, documented), a downloaded model produces
  a coherent completion; on host, `isAvailable()==false` and tests stay green. If a true
  on-device smoke can't run in the loop, ship the wiring + a host-mocked engine test and leave
  a crisp device-smoke checklist (mirrors the deploy-boundary pattern).

### D1.3 Compact local system prompt builder
Add `compactLocalSystemPrompt({projectName, modelToolSupport})` (extend the existing
`LocalAskAgent.systemPrompt`). It must be SHORT (weak models), state the read-only role +
the 4 read tools, and scale down for tiny models (e.g. 270M) using the catalog's
`ModelToolSupport` badge (`model_catalog.dart`). No server prompt layers.
- **AC-D1.3:** unit tests: prompt is < N chars, names only read tools, simpler variant for
  low-capability models.

---

## §5. DELIVERABLE 2 — In-chat model switch can pick a LOCAL model

### D2.1 ModelBadge offers local models
Extend `ModelBadge` (`model_badge.dart`) so its picker sheet uses `UnifiedModelPicker`
(cloud ☁️ server profiles + 🟢 downloaded local models). Selecting a local model sets the
chat's active profile to a client-side local `LlmProfile` (`localProfileFromEntry`), WITHOUT
calling `switch_profile` (that's server-only). Selecting a server model keeps today's
`switch_profile` behavior.
- Show the current lane clearly (badge reads e.g. "🟢 Gemma 2B (on-device)" vs "☁️ GPT-4o").
- **AC-D2.1:** widget tests: badge lists downloaded local models when capable; tap a local
  model → chat lane becomes local (no server call); tap a server model → `switch_profile`
  called. When not capable / no model downloaded, only server models show (no regression).

### D2.2 Per-conversation selected-model state
Ensure the selected (server-or-local) profile is held per-conversation and consulted by
`_send()` via `resolveChatLane`. Persist the choice for `local:` chats in
`local_conversations.modelId` (already a column); for server chats, in-memory is acceptable
for v1 (document it).
- **AC-D2.2:** widget test: switching to a local model then sending routes local; the badge
  reflects the choice across a rebuild.

---

## §6. DELIVERABLE 3 — Wire the send path to the local lane (resume + new + continue)

### D3.1 `_send()` routes to the local lane
In `chat_screen.dart::_send()`, after slash-command handling, branch on
`resolveChatLane(selectedProfile, localModelEnabled)`:
- `ChatLane.server` → existing path (unchanged).
- `ChatLane.local` → `applyProfileSelection` (dispose any pending server sandbox boot for this
  chat), then run `LocalAskAgent.ask()` and append both the user turn and the assistant reply
  via `LocalChatRepository.appendTurn()`. Show a local "thinking" indicator; stream if feasible.
- **AC-D3.1:** widget tests: with a local model selected, sending does NOT hit the server send
  service; user+assistant turns appear and persist (hydrate after rebuild). Server lane
  unchanged (existing chat_screen tests stay green).

### D3.2 Build the local context (compaction) for RESUME
When continuing an existing chat (server-cached transcript OR `local:` transcript) with a local
model, build the agent context = compact local system prompt + a **compacted summary of the
prior transcript** + relevant project file slices (via `ReadOnlyToolRegistry`). The summary must
fit a small window; prefer a deterministic/extractive compaction (recent turns verbatim + older
turns summarized) — NO server round-trip. Reuse the local title/derivation patterns where useful.
- **AC-D3.2:** unit test: compaction of a long transcript yields a bounded context that keeps the
  most recent turns + a summary head; empty/short transcripts pass through.

### D3.3 NEW local chat (fresh, no history)
A new chat with a local model under a project: no history summary needed — context = compact
prompt + project files. Create a `local:` conversation via `LocalChatRepository.startConversation`
(currently only the read path is wired) and append turns.
- **AC-D3.3:** widget test: start a new local chat under a project → ask → grounded answer →
  persists as a `local:` chat with the project's repoKey + chosen modelId.

### D3.4 Continue a SERVER chat locally (storage seam)
Decide + implement how a server-backed chat continued on a local model stores its new local turns
(so the user can switch back to the server model online without losing history). Document the seam
in the PRD's Resolved-Decisions section and in a `/docs` note. Keep account-isolation intact.
- **AC-D3.4:** test proving: switch a cached server chat to local → ask → local turn persists and
  renders; switching back to the server model still shows the original server transcript; no
  cross-account leakage.

---

## §7. DELIVERABLE 4 — Synced IDE chats: cache offline + continue with a local model

### D4.1 Persist synced IDE chat transcripts to drift
Add a drift table (account-scoped, `schemaVersion` bump + additive migration) for IDE-chat
detail transcripts, e.g. `cache_ide_chats` (id, account_id, repoKey, title, rawJson/transcript,
fetchedAt). `IdeChatsService.getChat(id)` becomes stale-while-revalidate: emit cached instantly,
fetch + upsert when online, cache-only when offline. `ExternalIdeChatScreen._load()` reads the
cache first so a synced chat is readable OFFLINE.
- **AC-D4.1:** widget test: a previously-opened synced chat renders its transcript offline from
  cache; isolation: account B can't read account A's cached IDE chats. pytest not needed (client).

### D4.2 "Continue in GoCode" can target a local model + works offline
`continue_in_gocode.dart` seeds a new chat from the synced transcript. Make it:
- Carry the transcript seed into the chat as today (`buildIdeSeedMessage`), but ALSO let the user
  pick a local model once inside (D2 badge already enables this).
- **Offline**: when offline OR when the user picks a local model, seed a **`local:` chat** (not a
  server sandbox) — context = compact local prompt + the (compacted) imported transcript +
  project files. Online + server model keeps today's server flow.
- Honor the repo it resolves to (the running sync-autopilot Homer loop adds auto-repo-resolve;
  do not fight that — read from the resolved repo if present, else the picker).
- **AC-D4.2:** widget tests: offline "Continue in GoCode" creates a local: chat seeded with the
  transcript and answers via the local model; online with a server model unchanged.

---

## §8. DELIVERABLE 5 — Offline new-chat path + fix remaining offline breakages

### D5.1 Local-only new-chat creation path (offline-capable)
`new_chat_picker_screen.dart` + `sandbox_warmup_controller.dart`: when offline (or the user
chose a local model up front), create a **`local:` conversation** instead of POSTing
`stream-start`. The composer + voice prompt show immediately (consistent with the prior new-chat
UX overhaul); no failed warmup. Online + server model keeps the sandbox warmup.
- **AC-D5.1:** widget test: offline → tap New Project / a project → lands in a usable local chat
  (no stream-start POST, no failed-warmup state); online server path unchanged.

### D5.2 Fix offline break points in chat/new-chat/synced flows
Make these degrade gracefully offline (no hard failures / silent dead UI):
- **Model badge** profile fetch (`new_chat_screen.dart` / `model_badge.dart`): offline → show
  cached profiles (`cache_profiles`) + any downloaded local models; never spin forever.
- **Branch picker / default-branch resolve**: offline → use the last-known/default branch from
  cache; no network hang.
- **Warm-on-open re-warm** for server chats: offline → skip silently (read from cache), don't
  surface an error.
- **Image sends**: keep the existing "reconnect to send images" guard; ensure local lane also
  clearly states images aren't supported on-device (or strips them) rather than erroring oddly.
- **AC-D5.2:** widget tests for each: offline renders a usable surface from cache; no infinite
  spinners; online behavior unchanged.

### D5.3 Offline project files for the local agent (the read root)
The local agent needs project files to answer questions. The "Make available offline" toggle is
currently a SHIM (`offline_project_controller.dart` returns null / "coming soon"). Land a minimal
offline file root so `ReadOnlyToolRegistry(projectRoot)` has real files to read offline:
- Implement the per-project text-file download/mirror (the source PRD's T-L7c2) OR clearly scope
  it: if a full mirror is too big for this loop, ship a bounded "download key project files"
  path and document the limit. The local agent MUST have *something* real to read, else AC-A2 fails.
- **AC-D5.3:** with a project made-available-offline, the local agent can read its files in
  airplane mode and ground an answer; account-isolated; respects size caps.

---

## §9. Acceptance criteria (whole-PRD gate)

A1. **Online local Ask:** pick a downloaded local model in ANY chat (resume/new/synced) → the
    send routes on-device (no server call) and answers grounded in project files.
A2. **Offline local Ask:** in airplane mode: open a project → new OR resumed OR synced chat →
    pick local model → ask → grounded answer; turns persist to `local_events` and survive restart.
A3. **In-chat switch:** ModelBadge lists downloaded local models (when capable) + server models;
    switching to local routes local, switching to server keeps `switch_profile`.
A4. **Resume compaction:** continuing a long chat with a local model uses a bounded compacted
    context (recent verbatim + summary head); new local chats skip the summary.
A5. **Synced offline:** a previously-opened synced IDE chat is readable offline (drift cache); and
    "Continue in GoCode" can continue it with a local model (offline → local: chat).
A6. **Offline new-chat:** a new chat can be created offline as a local chat (no failed sandbox).
A7. **Offline break-fixes:** model badge, branch picker, warm-on-open, image guard all degrade
    gracefully offline; no infinite spinners or dead UI.
A8. **Isolation:** two accounts on one device never see each other's local chats / cached IDE
    chats / offline files.
A9. **Quality:** `flutter analyze` = No issues found!; no NEW flutter test failures vs baseline;
    new unit/widget tests green; native engine host-safe (no native compile in `flutter test`).
A10. **Online too:** every local-lane feature works online as well as offline (offline is not a
    precondition — it's an additional capability).

## §10. Out of scope
- The write-capable `local_edit/` lane (separate PRD).
- Server-side changes (this is a client/Flutter PRD — no overlay `.py`, no Docker rebuild).
- Re-speccing T-L1…T-L8 foundations that already shipped — extend/wire them, don't rebuild.
- Background/autonomous local runs (foreground-only, lazy load/unload per the source PRD).
- The running sync-autopilot loop's files (`external_ide_chat_screen.dart` auto-repo-resolve is
  THEIRS; coordinate by reading the resolved repo, don't re-implement it).

## §11. Task checklist (Homer tracker derives from this)
- [ ] D1.1 (dart): production `localModelEnabledProvider` (device-capable + model-downloaded + mobile); unit tests. (§4)
- [ ] D1.2 (dart): land `LlamaCppInferenceEngine` on-device (fcllama load+smoke), host-safe; engine wired when enabled; device-smoke checklist. (§4)
- [ ] D1.3 (dart): `compactLocalSystemPrompt` (short, read-only role, scales for tiny models); unit tests. (§4)
- [ ] D2.1 (dart): ModelBadge uses UnifiedModelPicker → lists downloaded local models; local select = client profile (no switch_profile); server select unchanged; widget tests. (§5)
- [ ] D2.2 (dart): per-conversation selected-model state consulted by _send via resolveChatLane; persist local choice in local_conversations.modelId; widget test. (§5)
- [ ] D3.1 (dart): _send routes ChatLane.local → LocalAskAgent + LocalChatRepository.appendTurn; server lane unchanged; widget tests. (§6)
- [ ] D3.2 (dart): resume compaction builder (recent verbatim + summary head + project file slices); unit test. (§6)
- [ ] D3.3 (dart): NEW local chat under a project (startConversation + append); widget test. (§6)
- [ ] D3.4 (dart): server-chat-continued-locally storage seam + switch-back-to-server intact; isolation test. (§6)
- [ ] D4.1 (dart): drift cache table for synced IDE chat transcripts (schema bump + migration); stale-while-revalidate; readable offline; isolation. (§7)
- [ ] D4.2 (dart): Continue-in-GoCode targets a local model + offline seeds a local: chat; widget tests. (§7)
- [ ] D5.1 (dart): offline/local new-chat path (local: conversation, no stream-start); widget test. (§8)
- [ ] D5.2 (dart): offline break-fixes (model badge / branch picker / warm-on-open / image guard) degrade gracefully; widget tests. (§8)
- [ ] D5.3 (dart): minimal offline project-file root for ReadOnlyToolRegistry (or bounded scope + documented limit); airplane-mode read test; isolation. (§8)
- [ ] FINAL: flutter analyze clean; no NEW test failures; new tests green; engine host-safe; SUMMARY.md updated; §9 A1–A10 met. (§9)

## §12. Open questions for the loop (oracle — don't guess)
- **Compaction strategy** for resume: extractive (recent verbatim + truncated head) is preferred
  (no network, deterministic). If a model is too weak even for that, escalate — but do NOT add a
  server round-trip for summarization (defeats offline). Confirm a char/token budget per the
  catalog model sizes.
- **Server-chat-continued-locally storage** (D3.4): pick the SIMPLEST isolation-safe seam. If
  mirroring server turns into local_events risks divergence, prefer keeping local turns in a
  side store keyed by the server chat id. Document the choice.
- **Offline project files** (D5.3): if a full repo mirror is too heavy for this loop, scope to a
  bounded "download these files" and document the cap rather than leaving the read root empty
  (an empty root makes the local agent useless — A2 would fail).
- **Native engine device smoke** (D1.2): if a real-device run isn't possible inside the loop,
  ship the wiring + host-mocked tests and leave an operator device-smoke checklist (do NOT fake a
  passing on-device smoke).
