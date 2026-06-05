---
tags: [project-doc, openhandapp, gocode, offline, local-model, on-device, ask-mode, prd, architecture]
date: 2026-06-05
status: planned
issue: "GoCode — Offline Ask (on-device local LLM, read-only ASK mode)"
depends_on: "docs/POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md (the offline cache/local-first DB + connectivity + download infra are prerequisites)"
supersedes_note: "Net-new feature. NOT part of the offline-cache batch — that PRD caches API responses for READ; this PRD adds an on-device model that can ANSWER offline."
---

# PocketHands — Offline Ask (On-Device Local Model) PRD

> **One-line pitch.** After the offline-cache work lands, a user can download a
> small local LLM **from inside the app**, pick a project, start a chat, and ask
> questions about that project **completely offline** (e.g. on a flight) — with a
> **read-only, cannot-touch-your-files** guarantee. The dumb little model on your
> phone physically cannot edit, add, or delete anything. That safety guarantee is
> the selling point: peace of mind + a genuinely offline-functional app.
>
> **Author convention.** Mirrors the offline-cache sub-PRD: each task (T-L1 … T-Ln)
> is independently shippable, ordered so the app is never left broken, has its own
> verification step, and ends with a commit. Written for execution by a human one
> task at a time OR as a Ralph loop. **The user will do all manual/ADB testing
> after Ralph ships — Ralph still writes + runs unit/widget tests per task.**

---

## 0. Relationship to the offline-cache PRD (READ THIS FIRST)

This PRD **builds on top of** `POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md`. That
PRD (running now) delivers the foundation this one needs:

| Cache PRD gives us | This PRD reuses it for |
|---|---|
| `drift` SQLite DB (`AppDatabase`), account-namespaced | Storing local chats + downloaded-model registry + per-project offline file index |
| `connectivity_plus` + `ConnectivityController` (online/offline) | Deciding when local-model lane is even offered / auto-engaged |
| Stale-while-revalidate repositories + `account_id` scoping | The local-chat repository slots into the SAME pattern so a local chat "appears and loads as if it came from the server" |
| Outbox pattern (offline → flush on reconnect) | NOT used here — local chats never sync (see §3 N-rules) |

> **Hard ordering rule.** This PRD MUST NOT start until the offline-cache PRD is
> merged (its drift DB + connectivity controller exist). If queued after it via the
> Ralph queue, that ordering is automatic (queue advances only on clean completion).

There are **two distinct local-project download concerns** this PRD introduces and
the cache PRD did NOT cover:

1. **Local *model* download** — pulling a GGUF model file into app storage.
2. **Local *project files* download** — pulling a chosen repo's files onto the
   device so the model has something to grep/read (the cache PRD only caches
   *rendered API responses*, not actual repo source).

Both are net-new and scoped here.

---

## 1. Problem statement (verbatim user intent, distilled)

The user wants, after the cache upgrade:

1. **Download a recommended local model from within the app** (no sideloading a
   GGUF by hand). As soon as one model is downloaded, **the app is effectively
   fully functional offline — even if only in ASK mode.**
2. A **local-model chat** that is **read-only ASK mode** — it can read/grep/list
   project files and answer, but **physically cannot edit/add/delete files**. This
   is a *guaranteed* safety property, surfaced to the user as peace-of-mind.
3. **Hybrid routing, per-chat, by model selection.** If the chat's selected model
   is a **local** model → the chat runs through a **local on-device session**
   (a lightweight "local sandbox", spin-up target ~1s), NOT the server Docker
   sandbox. If a server session had started booting for that chat, **dispose of
   it**. All **non-local** chats keep the existing server Docker flow untouched.
4. **Local chats stay on the device.** No server sync at all for local chats. BUT
   they must be wired into the **cache/download logic** so they appear and load in
   the chat list **as if they came from the server** (seamless UX).
5. **Completely usable offline.** Pick a project, start a local chat, ask — with no
   network — and get answers grounded in that project's locally-available files.
6. **Efficiency is a first-class requirement** — model + inference must be as
   lean as the device allows; foreground-first (light background at most).

---

## 2. Current architecture — ground truth the PRD must work with

> Audited 2026-06-05. Re-audit the specific file:line refs at implementation time;
> the cache PRD will have moved some of these (it refactors providers → repositories).

- **No on-device inference exists.** No `llama.cpp`, no GGUF runtime, no MediaPipe
  GenAI, nothing. The app is a thin client to the WSL OpenHands server today.
- **Chats are server-owned.** A conversation = a server `AppConversation` with a
  server-side `sandbox_id` (Docker). The chat screen
  (`lib/features/conversations/chat_screen.dart`) streams server events. There is
  no concept of a chat whose compute is local.
- **Model selection is per-conversation** via `LlmProfile`
  (`lib/features/conversations/profiles_service.dart`). The active profile decides
  which LLM the *server* calls. There is no "local model" profile kind.
- **After the cache PRD:** there will be a `drift` `AppDatabase`, a
  `ConnectivityController`, account-namespaced repositories, and `toJson` on
  `AppConversation` / `Repository` / `ConversationEvent` / `LlmProfile`. **This
  PRD assumes all of that exists** (it is `depends_on`).
- **Build-safety caveat carries over.** Native deps must be vetted against the
  `record_platform_interface` / Linux-target note in `pubspec.yaml` exactly like
  the cache PRD's T-C1. A native inference engine is a *much* heavier native dep
  than drift — T-L1 is therefore an even more important build-safety gate.

### Hard constraints (must hold for every task)

- **READ-ONLY is a hard guarantee, not a convention.** The local-model tool
  surface MUST expose only read/grep/list/glob. There is NO write/edit/delete tool
  in the local lane, by construction. This is enforced in code (the tool registry
  for the local engine simply does not contain mutating tools) AND asserted by
  tests. This is the headline safety property — treat any path that could let the
  local model mutate files as a release blocker.
- **Per-user isolation (AGENTS.md rule 3).** Downloaded models are device-global
  (a model file is not user data), but **local chats, the offline file index, and
  any per-project context are account-namespaced** (`github:<id>`) exactly like the
  cache. Two accounts on one device never see each other's local chats.
- **Server flow is sacrosanct.** Non-local chats MUST behave EXACTLY as today.
  The local lane is strictly additive; if `localModelEnabled == false` or no model
  is downloaded, the app is byte-for-byte the current behaviour.
- **No secrets on device beyond what already exists.** Model files + repo files +
  local chats are not secrets; JWTs stay in secure storage. Don't widen the
  secret surface.
- **Cross-platform build safety.** iOS + Android both must build in debug AND
  release after EVERY task (T-L1 proves the inference engine compiles before any
  feature lands).

---

## 3. Goals & non-goals

### Goals (this PRD)
- **G1.** Ship an in-app **Model Manager**: browse a curated list of recommended
  local GGUF models, see size + RAM requirement + a device-capability check,
  download with progress, delete to reclaim space. As soon as ≥1 model is
  downloaded, the offline-ask lane is available.
- **G2.** A **local-model chat lane**: selecting a local model for a chat routes
  inference on-device through a local engine; spin-up of a local "session" targets
  ~1s; any server session that began booting for that chat is disposed.
- **G3.** **Read-only ASK mode, guaranteed in code.** The local engine's tool
  registry contains ONLY `read_file`, `grep`, `list_dir`, `glob` (read-only). No
  mutation is possible. Surface a visible "Read-only • on-device" badge + a
  first-run explainer so the user *feels* the safety.
- **G4.** **Local chats persist on-device** and appear in the chat list seamlessly
  via the cache layer — indistinguishable from server chats in the list UI, except
  for a small "On-device" chip. They are NEVER synced to the server.
- **G5.** **Per-project offline files**: a per-project "Make available offline"
  toggle downloads that repo's text files into an account-namespaced local index
  the model can grep/read. Not all 120 projects by default — opt-in per project.
- **G6.** **Completely offline-capable**: with one model + one project's files
  downloaded, the full pick-project → start-local-chat → ask → answer loop works
  in airplane mode.
- **G7.** **Efficiency**: model loads lazily, unloads on memory pressure / chat
  close; inference is foreground-bound; KV-cache + quantization tuned for mobile.
- **G8.** **Per-user isolation** of local chats + offline file index, verified.

### Non-goals (explicitly OUT — separate future work)
- **N1.** Local model **editing files** of any kind. READ-ONLY only. (This is the
  whole safety pitch — do not weaken it.)
- **N2.** **Background / set-and-forget local runs** while the app is closed or
  the screen is locked. OS background limits make multi-hour offline inference
  infeasible (Android `dataSync` FGS is capped ~6h/24h and Doze kills it in
  ~20–30 min; iOS suspends within seconds). Local inference is **foreground-only**,
  optionally with a *light* foreground-service keep-alive while the app is visible.
- **N3.** **Syncing local chats to the server.** Local chats live and die on the
  device. (They DO get wired into the cache/list logic so they *look* server-backed.)
- **N4.** **MCPs / Sentinel / Ralph / Autopilot in the local lane.** None of those
  work offline. The local lane is a plain read-only Q&A agent over local files.
- **N5.** **Image/photo attachment** in local chats (would need a VLM — bigger,
  slower; text-only models for v1). Possible later as a separate PRD.
- **N6.** **Local *write/agentic* mode** (edit-capable local worker). Explicitly
  punted; if ever revisited it's a distinct PRD with its own safety design.
- **N7.** **Downloading ALL projects' files by default.** Strictly opt-in per
  project (storage + battery). A global "auto-offline recent N" setting is a
  parking-lot item, not this PRD.
- **N8.** **Continuing a local chat on the server** (or vice-versa). A chat is
  born local or server and stays in its lane for v1.

---

## 4. Architecture decision

### 4.1 Inference engine — **decision: `llama.cpp` via a Flutter binding (GGUF), text-only**

Evaluated the realistic mobile on-device options (mid-2026):

| Option | Pros | Cons | Verdict |
|---|---|---|---|
| **`llama.cpp` (GGUF) via Flutter FFI/plugin** | Native OpenAI-style tool calling for Qwen2.5/2.5-Coder, Llama 3.x, Hermes; ARM NEON/i8mm/KleidiAI kernels; runs any GGUF; mature; CPU-only forks exist for Android | Heavy native build; per-platform packaging; FFI/JNI glue | ✅ **Chosen** — only option with proven tool-calling + bring-any-GGUF |
| **Google AI Edge / MediaPipe GenAI FC SDK** | First-party Android, built-in function-calling formatters (Gemma/Llama/Hammer) | Android-first (iOS story weaker); model set narrower; less "any GGUF" | ⚠️ Possible Android-only fallback; not primary |
| **MLC / other runtimes** | Fast | Packaging + model-conversion friction; smaller tool-calling story | ❌ Not for v1 |

**Why `llama.cpp`:** it's the only path that gives (a) **bring-any-GGUF** (so the
curated model list can evolve without app updates), (b) **native tool calling**
(needed for read/grep/list as structured tool calls) for the exact small models we
recommend (Qwen2.5/3.5 family, Gemma), and (c) a **shared C++ core across iOS +
Android** (we ship both). We will consume it through a maintained Flutter binding
if one is suitable, else a thin first-party FFI plugin wrapping the prebuilt
`llama.cpp` static lib. **T-L1 is the gate that proves this compiles + links on
both platforms with an empty/no-op inference call before any feature is built.**

### 4.2 Recommended models (curated list — text-only, tool-capable, mobile-sane)

The Model Manager ships a **curated catalog with genuine variety** — multiple
**companies**, **sizes**, and **capability levels** so the user can pick by device +
need — as a JSON/asset (updatable, data-not-code), gated by a runtime RAM check. All
`Q4_K_M` unless noted. **Tool-calling (✅ Tools)** matters most for ASK-mode's read/grep
tools; non-tool models still work via a prompt-based fallback but are labelled.

| Model | Company | ~Size (Q4) | Min RAM | Tools | Tier label |
|---|---|---|---|---|---|
| **Gemma-3 270M-it** | Google | ~0.3 GB | 3–4 GB | ⚠️ weak | "Tiny — fastest, weakest" |
| **Llama 3.2 1B-it** | Meta | ~0.8 GB | 4–6 GB | ⚠️ basic | "Tiny+ — ubiquitous" |
| **Qwen3.5 ~0.8B** | Alibaba | ~0.5 GB | 4–6 GB | ✅ | "Small — balanced" |
| **SmolLM3 3B** | HuggingFace | ~1.9 GB | 6–8 GB | ⚠️ basic | "Small+ — fully open" |
| **Llama 3.2 3B-it** | Meta | ~2.0 GB | 6–8 GB | ✅ | "Mid — solid all-rounder" |
| **Phi-4 mini** | Microsoft | ~2.1 GB | 6–8 GB | ✅ | "Mid — best at code, lean" |
| **Gemma-4 E2B** (≈2.3B eff.) | Google | ~1.3 GB | 6–8 GB | ✅ | "★ Recommended (mobile sweet spot)" |
| **Qwen3.5 4B** | Alibaba | ~2.5 GB | 8 GB+ | ✅ | "Best small — strong tools" |
| **Gemma-4 E4B** (≈4.5B eff.) | Google | ~2.5 GB | 8 GB+ | ✅ | "Best — needs RAM, multimodal-capable" |

> **Variety on purpose:** 5 companies (Google, Meta, Microsoft, Alibaba, HuggingFace),
> sizes from ~0.3 GB to ~2.5 GB, levels from "tiny/fast" to "best/needs-RAM". The
> default ★ is **Gemma-4 E2B** (the 2026 on-device sweet spot per current benchmarks:
> ~2B effective, strong tool-calling, Apache-2.0). **Phi-4 mini** is surfaced as the
> "best at code" pick; **Llama 3.2** for users who want Meta; **SmolLM3** for the
> fully-open crowd.
>
> Exact model IDs/URLs are resolved at implementation time against current HuggingFace
> availability (versions move fast — keep the catalog swappable). The device-capability
> check (total RAM, arm64) hides models the device can't run and warns near the line.
> A blunt quality disclaimer shows on all tiers; tool-calling reliability is badged per
> model (✅ vs ⚠️) so users don't expect agentic behaviour from a 270M model.

### 4.3 Hybrid routing — **per-chat, decided by the selected model's kind**

The routing decision is made by **the chat's selected `LlmProfile` kind**:

```
                    user opens / starts a chat
                              │
                 selected model is LOCAL?  ──── no ──▶  EXISTING server flow
                              │                          (Docker sandbox, MCP,
                             yes                           streaming) — UNCHANGED
                              ▼
        dispose any server session that began booting for THIS chat
                              ▼
        spin up LOCAL SESSION (target ~1s): mmap/load GGUF if not resident,
        attach read-only tool registry scoped to this project's local files
                              ▼
        run the ASK loop on-device; persist turns to drift (local-chat tables)
```

Key rules:
- **Model kind drives everything.** Add a `LlmProfile.kind ∈ {server, local}` (or
  a `localModelId` field). A profile pointing at a downloaded GGUF = `local`.
- **Switching a chat's model to local mid-life** (allowed for a NEW/empty chat;
  for an existing server chat, treat as starting a new local chat — do NOT migrate
  server history into the local lane in v1, per N8). When a chat becomes local,
  **tear down any server session/sandbox boot for it** so we don't leak a Docker
  sandbox. When it becomes/stays server, never spin a local session.
- **One local session at a time** is fine for v1 (single foreground chat). The
  engine loads the model once and reuses it across local chats; dispose on memory
  pressure or when leaving the local chat for long enough.

### 4.4 Local "session" / sandbox model

- A **local session** is NOT a Docker container — it's an in-process context:
  a loaded GGUF + a read-only tool executor bound to one project's local file root
  + a conversation context buffer. Spin-up = "ensure model resident (lazy load) +
  bind tools" → ~1s when the model is already mmap'd; first-ever load is slower
  (8–12s cold) so show a one-time "warming up the on-device model" state.
- **Disposal**: closing the local chat (or app backgrounded past a threshold)
  unbinds the session; the model may stay mmap'd briefly (warm) then unload under
  memory pressure. Never hold the model resident in the background indefinitely.

### 4.5 Read-only tool surface — **the safety guarantee, enforced structurally**

The local engine is handed a tool registry containing ONLY:
- `list_dir(path)` — list entries under the project root (sandboxed to the root).
- `read_file(path, maybe_range)` — read a text file under the root.
- `grep(pattern, maybe_glob)` — search file contents under the root.
- `glob(pattern)` — find files by name pattern under the root.

There is **no** `write_file`, `edit_file`, `delete`, `run_command`, or any network
tool. The path executor **hard-confines** every path to the project's offline root
(reject `..` traversal, absolute escapes, symlinks out). Because the mutating tools
literally do not exist in the local registry, "the model breaks/edits my files" is
**impossible by construction** — not merely disallowed by prompt. T-L tests assert
the registry contains no mutating tool and that path-escape attempts are rejected.

### 4.6 Local file index (per-project offline files)

- Per project, a **"Make available offline"** toggle (Project screen). When ON
  while online, download that repo's **text files** (skip binaries/large blobs;
  size + count caps; respect `.gitignore`-style excludes) into an
  account-namespaced app-private dir: `…/offline/<account_id>/<repo_key>/…`.
- A `drift` table `offline_projects (account_id, repo_key PK, root_path,
  file_count, bytes, synced_at, status)` tracks what's available offline. The
  grep/read tools operate over `root_path`.
- Refresh-on-demand while online (re-pull changed files). Eviction = user toggles
  off, or LRU under a storage cap. This is the "idea C" local-project download,
  scoped to **read-only text** for ASK mode (no local git, no working-tree writes).

### 4.7 Local-chat persistence — **looks server-backed, never synced**

- Local chats are stored in account-namespaced drift tables that **parallel** the
  cache tables so the existing chat-list repository can **union** server-cached
  conversations + local conversations and present one list:
  - `local_conversations (account_id, id PK, repo_key, title, model_id,
    created_at, updated_at, raw_json)` — `id` uses a `local:` prefix to avoid
    collision with server ids.
  - `local_events (account_id, conversation_id, event_id PK, seq, role, content,
    created_at)` — the on-device transcript (user asks + model answers + tool
    traces).
- The chat-list provider (refactored to a repository by the cache PRD) gains a
  local source; list items render identically with a small **"On-device"** chip.
  Opening a `local:`-prefixed conversation routes to the local lane; opening a
  server conversation is unchanged.
- **No outbox, no sync.** Local chats are intentionally device-only (N3). They are
  wired into the **cache/list/load** path purely for seamless UX, as the user asked.

---

## 5. Task breakdown (ordered, each independently shippable)

> Ordering principle: prove the native engine compiles FIRST (highest risk), then
> model download, then the read-only engine + tools, then a single end-to-end local
> chat slice, then file index, then list integration + polish. **The app must build
> + pass tests after every task. Commit after each.** Server flow stays untouched
> throughout (every task is additive behind a `localModelEnabled` capability gate).

### T-L1 — Native inference engine: dependency + build-safety gate
- Add the `llama.cpp` Flutter binding (or a thin first-party FFI plugin wrapping a
  prebuilt `llama.cpp` static lib), arm64 only. NO feature code yet — just a
  `LocalInferenceEngine` interface with a no-op `isAvailable()` + a smoke method
  that loads a tiny bundled/fixture GGUF and returns one token.
- Gate ALL of it behind a `localModelEnabled` flag (default OFF) so nothing changes
  for users until later tasks flip it on.
- **Verify:** `flutter build apk --debug` AND `--release`, plus
  `flutter build ios --no-codesign` (debug + release) all succeed. `flutter
  analyze` clean. A unit/integration smoke test loads the fixture GGUF and gets a
  token on a real arm64 target (or documents the device-only nature if CI can't).
  **This is the make-or-break gate** — if the native engine won't link on both
  platforms, STOP and escalate before writing features.

### T-L2 — Model Manager: catalog + download + storage
- Add a curated model catalog (asset/JSON, swappable) with id, display name, URL,
  size, min-RAM, tier, sha256.
- Add a `ModelManagerService` + drift `local_models (id PK, path, bytes, sha256,
  downloaded_at, status)`. Device-capability check (total RAM, arm64) filters/warns.
- **Live download progress tracker (explicit):** streamed/chunked download with a
  **real-time progress bar** showing **percent + downloaded/total (e.g. 612 MB / 1.3
  GB) + transfer speed + ETA**. Support **pause/resume** (HTTP Range when the server
  allows; otherwise restart) and **cancel** (cleans the partial file). On completion,
  **sha256 checksum-verify** before marking `downloaded` (a failed checksum deletes the
  partial + surfaces a retry). Survive app backgrounding where the OS permits; on kill
  mid-download, the partial is resumable or cleanly restartable. Each model row in the
  list reflects its own live state (queued → downloading X% → verifying → ready).
- Add the **Model Manager screen** (Settings → "On-device models"): per-model cards
  grouped by tier/company, each showing size, min-RAM, **Tools ✅/⚠️** badge, the live
  progress UI while downloading, downloaded vs available state, delete-to-reclaim, total
  disk usage, and the blunt quality disclaimer.
- **Verify:** unit tests for catalog parsing, capability filtering, checksum verify, and
  the download state machine incl. **progress callbacks (percent/speed/ETA), pause/
  resume, cancel-cleans-partial, and checksum-fail-deletes-partial** (mock the HTTP with
  a chunked body). Widget tests for the screen states (available / downloading-with-live-
  progress / verifying / downloaded / incompatible). Build green both OS.

### T-L3 — Read-only tool registry + path-confined executor
- Implement `read_file`, `grep`, `list_dir`, `glob` as pure read-only tools bound
  to a `rootPath`. Hard path-confinement: reject `..`, absolute escapes, and
  out-of-root symlinks. NO mutating or network tools exist in this registry.
- **Verify:** unit tests proving (a) the registry exposes exactly the 4 read tools
  and ZERO mutating tools; (b) path-escape attempts (`../`, abs paths, symlink-out)
  are rejected; (c) grep/read/list return correct results over a fixture tree.
  This task encodes the safety guarantee — make the "no mutating tool" assertion a
  red-on-regression test.

### T-L4 — Local ASK agent loop (engine + tools, no UI yet)
- Wire `LocalInferenceEngine` (T-L1) + read-only tools (T-L3) into a
  `LocalAskAgent` that runs a bounded tool-calling loop: system prompt = "read-only
  assistant for project X; you may grep/read/list; you cannot modify anything",
  parse tool calls, execute, feed back, produce a final answer. Cap iterations +
  total time (mobile efficiency). Stream tokens out.
- **Verify:** an integration test over a fixture project: ask "what does function
  Y do?" / "where is auth handled?" and assert the agent issues grep/read tool
  calls and returns a grounded answer (allow model-quality slack — assert tool
  usage + non-empty grounded response, not exact wording). Assert it NEVER attempts
  a mutating action (none exist) and respects iteration/time caps.

### T-L5 — Local LlmProfile kind + hybrid routing + Local/Cloud badges
- Extend `LlmProfile` with `kind ∈ {server, local}` (+ `localModelId`). A profile
  bound to a downloaded model is `local`.
- **Unified model picker with badges (explicit):** downloaded local models appear in
  the **SAME** model selector as cloud models — selectable exactly like a normal model,
  not hidden in a separate flow. Every entry carries a clear badge:
  **🟢 "Local"** (on-device, read-only) vs **☁️ "Cloud"**. Local models are grouped/
  labelled "On-device (read-only)" but live in the same picker so switching between a
  cloud and a local model is one tap. The badge also shows on the **per-chat model
  badge** (the existing model-badge surface) so you always know which lane a chat uses.
- Routing: when a chat's selected model is `local`, route to the local lane and
  **dispose any server session/sandbox boot for that chat**; when `server`, the
  existing flow runs unchanged. Add the `local:` id prefix scheme.
- **Verify:** unit tests for `kind` (de)serialization (round-trips via the cache
  PRD's `toJson`), the routing decision function (local vs server), and the
  "dispose server session on switch-to-local" path (mock the session manager).
  **Widget tests:** the unified picker lists both a downloaded local model AND cloud
  models; the local entry shows the **"Local"** badge and cloud entries the **"Cloud"**
  badge; selecting the local one binds a `local` profile; the per-chat model badge
  reflects the selected lane. Server-only chats: assert zero behavioural change.

### T-L6 — Local-chat persistence + list integration (looks server-backed)
- Add `local_conversations` + `local_events` drift tables (§4.7), account-scoped.
  Persist each local turn (user ask, tool traces, model answer). On reopen, hydrate
  from drift so a local chat resumes exactly like a cached server chat.
- Union local conversations into the chat-list repository so they appear seamlessly
  in the list (with a small "On-device" chip). Opening a `local:` chat → local
  lane; server chat → unchanged.
- **Verify:** DAO tests prove account isolation (account A's local chats invisible
  to B). Repository test proves the unioned list contains both sources and that a
  `local:` id routes locally. Widget test: list renders a local chat with the chip;
  opening it hydrates the transcript.

### T-L7 — Per-project offline files (the local file root)
- Add the per-project **"Make available offline"** toggle + `OfflineFilesService`
  that downloads a repo's text files (binary/size/count caps, gitignore-style
  excludes) into `…/offline/<account_id>/<repo_key>/`, tracked by
  `offline_projects` (§4.6). Refresh-while-online; evict on toggle-off / LRU cap.
- The `LocalAskAgent` (T-L4) binds its `rootPath` to this offline root.
- **Verify:** unit tests for include/exclude rules, size/count caps, and account
  namespacing of the path. Integration: with files downloaded, the agent's grep/
  read operate over the real offline root. Build green both OS.

### T-L8 — Offline UX, safety surfacing, efficiency + lifecycle
- First-run explainer for Offline Ask: "on-device, read-only, cannot change your
  files, quality is limited" — the peace-of-mind messaging. Persistent
  **"Read-only • On-device"** badge in local chats.
- Efficiency/lifecycle: lazy model load, unload on memory pressure / chat-close /
  background-past-threshold; optional light foreground-service keep-alive ONLY
  while the app is visible (NO background autonomous runs — N2). Wire the
  connectivity controller so the local lane is offered offline and the model
  picker makes the offline path obvious.
- **Verify:** widget tests for the explainer + badge + offered-offline state.
  Unit test for the load/unload lifecycle policy (mock memory-pressure + lifecycle
  events). `flutter analyze` clean; full build matrix green; flip `localModelEnabled`
  default ON behind the capability check.

---

## 6. Hard guardrails (apply to EVERY task — for Ralph)

1. **DEPENDS ON OFFLINE-CACHE PRD.** This PRD is queued to run AFTER the offline-cache
   PRD, so its drift DB + `ConnectivityController` + model `toJson`s should already
   exist. **Unattended-safe dependency handling (do NOT stop and wait for a human):**
   at the start of the first task, check for those primitives. If present → proceed
   normally. If a primitive is MISSING, do NOT reimplement the whole cache layer and do
   NOT block the loop — instead create the **minimal thin shim** needed for THIS PRD's
   task (e.g. a small connectivity check or a narrow local-store accessor), clearly
   marked `// SHIM: offline-cache primitive not found — see tracker`, log a one-line
   `.ralph/tracker.md` note, and continue. Keep shims minimal and additive so the real
   cache layer can replace them later without conflict.
2. **READ-ONLY IS NON-NEGOTIABLE.** The local engine NEVER gets a write/edit/delete/
   exec/network tool. If a task tempts you to add one, STOP — that's N1/N6, a future
   PRD. The "no mutating tool" test is a release gate.
3. **SERVER FLOW UNTOUCHED.** Every change is additive behind `localModelEnabled`.
   Non-local chats must be byte-for-byte unchanged. If you must edit shared chat
   code, prove server behaviour is identical with a test.
4. **PER-USER ISOLATION.** Local chats + offline file index + offline_projects are
   account-namespaced (`github:<id>`). Add a red-on-leak DAO test per new table.
5. **NO LOCAL-CHAT SYNC.** Local chats never POST to the server. They only feed the
   cache/list/load path for seamless display. Do NOT reuse the outbox for them.
6. **BUILD SAFETY EVERY TASK.** `flutter build apk` (debug+release) AND
   `flutter build ios --no-codesign` (debug+release) + `flutter analyze` clean
   after each task. The native engine (T-L1) is the highest-risk dep — gate it first.
7. **ONE TASK = ONE COMMIT.** Commit after each T-Lx with a clear message. Commit
   BEFORE any branch switch (AGENTS.md rule 5).
8. **EFFICIENCY IS A REQUIREMENT.** Lazy load, unload under pressure, bounded
   iterations/time. No model resident in the background. No autonomous background
   runs (N2).
9. **THE USER DOES MANUAL/ADB TESTING.** Ralph writes + runs unit/widget/integration
   tests; Ralph does NOT need a device for manual QA. Don't block on emulator UI
   testing — ship the automated tests and let the user verify on real hardware.

---

## 7. Risks & mitigations

| Risk | Mitigation |
|---|---|
| Native engine won't link on iOS or Android | T-L1 is a hard gate before any feature; arm64-only; fall back to MediaPipe GenAI (Android) if `llama.cpp` iOS packaging blocks |
| Model too big / device OOM | Capability check (RAM, arm64) filters catalog; tiered models; lazy load + unload on pressure; blunt quality/size disclaimers |
| Small-model answers are poor | Frame as "Offline Ask (beta)" with a disclaimer; it's a free offline bonus, not a replacement for server BYO-LLM |
| User fears the model edits files | READ-ONLY by construction + visible "Read-only • On-device" badge + first-run explainer = the *selling point*, not a risk |
| Background-run expectations | UX explicitly states foreground-only offline ask; no false "set and forget" promise for the local lane |
| Storage bloat from models + project files | Per-project opt-in only; disk-usage UI; delete/evict; LRU caps |
| Local chat ids collide with server ids | `local:` id prefix; tables are separate; list union keys on prefixed id |
| Server sandbox leak when switching to local | T-L5 explicitly disposes any server session boot for a chat that becomes local; tested |

---

## 8. Testing strategy

- **Unit/widget/integration only** (Ralph). Manual + ADB E2E is the **user's** job
  after ship (per their instruction).
- **Safety tests are first-class**: the "no mutating tool in the local registry"
  assertion and the path-confinement (`..`/abs/symlink) rejection tests are
  red-on-regression gates.
- **Isolation tests**: every new account-scoped table gets a DAO test proving
  account A ↛ account B visibility.
- **Server-unchanged tests**: prove non-local chats behave identically with the
  local lane present-but-unused.
- **Engine smoke**: T-L1 fixture-GGUF token test (device/integration), tolerant of
  CI's inability to run heavy native inference (document + guard if needed).

---

## 9. Definition of done

- [ ] A recommended local model is downloadable in-app, with progress + checksum +
      delete, gated by a device-capability check. ≥1 model downloaded ⇒ offline ask
      available.
- [ ] Selecting a local model for a chat routes inference on-device (~1s warm
      spin-up) and disposes any server session boot for that chat; non-local chats
      are byte-for-byte unchanged.
- [ ] The local engine is provably READ-ONLY (no mutating tool exists; path escapes
      rejected) — asserted by tests.
- [ ] A per-project "Make available offline" toggle downloads that repo's text
      files into an account-namespaced root the model greps/reads.
- [ ] In airplane mode: pick project → start local chat → ask → grounded answer,
      end to end.
- [ ] Local chats persist on-device, appear seamlessly in the chat list (with an
      "On-device" chip), hydrate on reopen, and NEVER sync to the server.
- [ ] Two accounts on one device never see each other's local chats / offline files.
- [ ] Lazy load + unload-under-pressure; no background autonomous runs; foreground-
      only inference.
- [ ] `flutter analyze` clean; all unit/widget/integration tests green; Sentinel
      pass; builds succeed on iOS + Android (debug + release).

---

## 10. Out-of-PRD follow-ups (parking lot)
- Local **write/agentic** mode (edit-capable on-device worker) — distinct PRD,
  distinct safety design (N1/N6).
- **VLM / image attach** in local chats (N5).
- **Free cloud-model providers** (OpenRouter/Groq/Gemini/Zen BYO-key) to remove the
  BYO-LLM setup screen — separate PRD; complements this offline lane.
- "Auto-offline recent N projects" global setting (N7).
- Continue-across-lanes (local ⇄ server chat migration) (N8).
- Background push-triggered prefetch / sync.



