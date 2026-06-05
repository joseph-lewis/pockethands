---
tags: [project-doc, openhandapp, gocode, hybrid, local-edit, on-device, offline, prd]
date: 2026-06-05
status: planned
issue: "GoCode — Full hybrid local-EDIT mode (edit-capable on-device lane over downloaded repos)"
origin: "The explicit N6 deferral of the Offline Ask PRD. Offline Ask is read-only by construction; THIS PRD adds the write/agentic local lane: download chosen repos, let a local model (or a configured cloud model) edit/add/delete files on-device, commit + push when back online, all without ever touching the server Docker isolation lane."
depends_on:
  - POCKETHANDS_OFFLINE_CACHE_PRD_2026-06-05.md   # local file cache + SWR
  - POCKETHANDS_OFFLINE_ASK_LOCAL_MODEL_PRD_2026-06-05.md  # local engine, model download, local sandbox, read tools
---

# PocketHands — Full Hybrid Local-EDIT Mode PRD

> **What this is.** Offline Ask (queued) gives you a *read-only* on-device chat: the
> local model can grep/read/list but **physically cannot change a file**. This PRD is
> the **edit-capable** sibling — the "biggest effort, do last" item the catalog and
> the Offline Ask PRD both deliberately parked (Offline Ask §N6). It lets a user:
>
> 1. **Download chosen repos** to the device (opt-in per project, not all 120).
> 2. Start a **local EDIT chat** that can `read/grep/list` **AND** `write/edit/
>    delete/move` files **within that downloaded repo only**, plus run a confined
>    set of local commands (format/test where feasible).
> 3. Work **fully offline** — the model (local GGUF) or, when online, a user-chosen
>    cloud model drives edits against the local working copy.
> 4. **Commit locally** as it goes; **push** (and optionally open a PR / hand off to
>    the server) **when connectivity returns**, with a notify on completion.
>
> It NEVER replaces the server Docker isolation lane for online chats. It is a
> **separate, opt-in, per-project local lane** with a strong **diff-review + undo**
> safety model (because here the model CAN change files — the opposite of Offline Ask).
>
> **Author convention.** Ordered, independently-shippable tasks (T-H1…T-Hn), verify +
> commit each. **User does manual/ADB testing after ship; Ralph writes/runs unit/
> widget tests per task.**

---

## 0. Relationship to the queued PRDs (READ FIRST)

This PRD is **strictly downstream** of two already-queued PRDs and must not duplicate
them. It **reuses** their primitives:

| From | Reused primitive | This PRD adds |
|---|---|---|
| **Offline Cache PRD** | Local file cache (SQLite/drift), SWR, connectivity detection, "loads as if from server" | A **real working-copy checkout** of the repo on disk (not just a read cache) |
| **Offline Ask PRD** | Local model engine (llama.cpp/GGUF), model download UI, "local sandbox" session, **read-only tool registry** (`read_file`/`grep`/`list_dir`/`glob`), path-confinement executor | A **write-capable tool registry** (`write_file`/`edit_file`/`delete`/`move` + confined `run`), a **diff-review/undo** layer, **local git** + deferred push |

**Hard rule:** the read-only registry from Offline Ask is **untouched**. This PRD adds
a *separate* write registry used ONLY in an explicit "Edit mode" local chat the user
opts into per project. Ask-mode stays physically incapable of writing (its guarantee
is a selling point — don't weaken it).

---

## 1. Problem statement (verbatim user intent, distilled)

The user wants, after offline-cache + offline-ask land:

1. **Download chosen repos for edit-capable offline work** — not all projects by
   default; an opt-in per-project "make this available offline (editable)" action.
2. A **local EDIT chat** where the model can actually change files on-device — add,
   edit, delete, move — confined to that one repo's working copy.
3. **Fully usable offline** — on a flight, edit code with a local model; or, the user
   can pick a cloud model when online for the same local working copy.
4. **Deferred sync**: commit locally while offline; **push/PR/hand-off to server** when
   connectivity returns; **notify** on completion (ties into the shipped notify lane).
5. The server Docker lane stays the default for normal online chats — this is an
   additional lane, opt-in, never a replacement.

---

## 2. Current architecture — ground truth this PRD builds on
- **Server lane (default):** online chats run in per-user JWT-isolated Docker
  sandboxes. Untouched here.
- **Offline Cache (queued):** drift/SQLite cache of conversations + a read cache of
  project files; SWR; `connectivity_plus` detection.
- **Offline Ask (queued):** on-device GGUF engine via llama.cpp FFI; model-download
  screen; a ~1s "local sandbox" session that binds a **read-only** tool registry to a
  project's local file root; hard path-confinement (no `..`, no symlink escape).
- **Git on device:** GoCode already does git operations server-side; on-device we need
  a local git capability (libgit2 via FFI, or a vetted Dart git, or shelling a bundled
  git) — see §4.3.
- **Notify lane (shipped):** FCM + local notifications; deep-link back into a chat.

---

## 3. Goals & non-goals

### Goals
- **G1. Per-project "Download for offline EDIT"** — opt-in action that does a real
  working-copy checkout (not just file cache) into a confined on-device repo root,
  with size/branch shown and a clear "remove offline copy" action.
- **G2. Local EDIT chat lane** — an explicit mode where the chat's tool registry
  includes **write/edit/delete/move + confined run**, bound to exactly one downloaded
  repo root. Drives with either the local GGUF model (offline) or a user-selected
  cloud/BYO model (online) — same local working copy either way.
- **G3. Diff-review + undo safety model** — because the model CAN write here, every
  mutating action is captured as a reviewable diff; the user can **accept/reject per
  hunk**, and there is a **one-tap undo / restore-to-checkpoint**. Optional
  "auto-apply" toggle for power users (off by default).
- **G4. Local git + deferred sync** — commit locally offline; when connectivity
  returns, **push** the branch and offer **open PR** / **hand off to a server chat**
  to continue with full Docker tooling; **notify** on completion.
- **G5. Strict per-repo confinement** — all read/write/run tools hard-confined to the
  one downloaded repo root; no traversal, no symlink escape, no host FS access.

### Non-goals
- **N1.** Running the **server's** MCPs / Sentinel / Ralph loops on-device. Local lane
  has a minimal local tool set only; heavy tooling stays server-side (hand-off in G4).
- **N2.** Editing repos that aren't explicitly downloaded-for-edit. No implicit pulls.
- **N3.** Multi-repo or cross-repo edits in one local chat (one repo root per session).
- **N4.** Replacing the server Docker lane for online chats (this is additive/opt-in).
- **N5.** Syncing local EDIT chats to the server transcript store by default (like
  Offline Ask, keep them local; they appear via the cache layer). Hand-off to a server
  chat is an explicit user action, not automatic.
- **N6.** Background autonomous local editing while the app is closed/locked — OS
  background limits make this unreliable (documented in prior feasibility analysis).
  Local EDIT is **foreground** (or via a foreground service with a visible
  notification) for v1.

---

## 4. Architecture decisions

### 4.1 Working copy vs. read cache
Offline Ask reads from the file *cache*. Edit mode needs a **real checkout** with a
`.git` so we can diff, commit, and push. Decision: a **dedicated on-device repo root**
per downloaded-for-edit project (e.g. `<app-docs>/offline-repos/<project-id>/`),
separate from the read cache. The cache layer is told this root exists so the repo
"loads as if from the server" in the project list (reuses cache PRD plumbing).

### 4.2 What drives the edits (model)
- **Offline:** the local GGUF engine from Offline Ask, now handed the **write
  registry**. Tool-calling models (Qwen2.5-Coder, etc.) emit structured tool calls;
  the executor applies them as reviewable diffs (§4.4).
- **Online:** the user may instead select a cloud/BYO model (their Opus/GPT/Groq/etc.)
  to drive the **same local working copy** — better quality when connected, still
  editing locally. Same write registry + diff-review path; only the model differs.

### 4.3 Local git
Pick ONE, in this order of preference (T-H4 decides empirically):
- **a) libgit2 via FFI** (`git2`/bindings) — full clone/commit/branch/push, no shell.
  Preferred; most robust cross-platform.
- **b) A vetted pure-Dart git** — simpler packaging, watch for push/auth gaps.
- **c) Bundled `git` binary shelled via the local sandbox** — heaviest packaging.
Auth for push reuses the user's existing GitHub/GitLab OAuth token (already in the
app for the server lane) — no new credential surface.

### 4.4 The safety model — diff-review + undo (this is the headline safety story)
Because the model CAN write here (unlike Ask mode), safety is **review + reversibility**,
not impossibility:
- Every mutating tool call (`write_file`/`edit_file`/`delete`/`move`) is **staged** as
  a diff against the working copy, NOT applied silently.
- The chat shows a **per-hunk accept/reject** review UI (like the shipped server-side
  review/merge sheet, reused where possible).
- A **checkpoint** is taken before each agent turn; **one-tap undo** restores it.
- **Auto-apply** is an explicit opt-in toggle (default OFF) for power users who trust
  the flow; even then, every turn is a checkpoint so undo always works.
- A confined **`run`** tool (format/lint/test) is allowlisted + sandboxed to the repo
  root, no network, time-boxed; OFF by default, opt-in per session.

### 4.5 Confinement (same rigor as Offline Ask, extended to writes)
The path executor hard-confines every read AND write path to the one repo root: reject
`..` traversal, absolute escapes, and symlinks pointing outside the root. The write
registry exists ONLY inside an explicit Edit-mode session bound to that root. Ask-mode
sessions keep the read-only registry, unchanged.

### 4.6 Deferred sync + hand-off
- Offline: commits accumulate on a local branch.
- On reconnect (`connectivity_plus`): offer **Push branch**, **Open PR**, and/or
  **Hand off to a server chat** (creates a normal server Docker chat on that branch so
  the user can continue with full MCP/Sentinel/Ralph tooling). **Notify** on push/PR
  completion via the shipped notify lane.

---

## 5. Task breakdown (ordered, each independently shippable)

### T-H1 — "Download for offline EDIT" (per-project working-copy checkout)
- Per-project action: clone/checkout the repo into `offline-repos/<project-id>/`
  (real `.git`), show branch + size, register it with the cache layer so it appears in
  the project list as offline-editable; add a "Remove offline copy" action.
- **Verify:** unit tests for checkout/register/remove + size accounting; isolation
  (root is per-project, per-user). Builds green.

### T-H2 — Write-capable tool registry + confined executor (no model yet)
- Implement `write_file`/`edit_file`/`delete`/`move` tools that **stage diffs** against
  a bound repo root, plus the path-confinement guard extended to writes. Keep the
  Offline Ask read registry separate and untouched.
- **Verify:** unit tests: each write tool stages (not applies) a correct diff;
  path-escape attempts (`..`, abs, symlink-out) are rejected; read registry unchanged.

### T-H3 — Diff-review + undo UI (per-hunk accept/reject, checkpoint restore)
- A review surface (reuse the server review/merge sheet pattern) to accept/reject
  staged hunks; pre-turn checkpoint + one-tap undo; auto-apply toggle (default OFF).
- **Verify:** widget tests: stage→review→accept applies; reject discards; undo restores
  checkpoint; auto-apply path still checkpoints.

### T-H4 — Local git (clone/commit/branch) + auth reuse
- Wire the chosen local-git backend (§4.3): commit staged+accepted changes to a local
  branch; reuse existing OAuth token plumbing for later push.
- **Verify:** unit/integration: commit produces a valid local history; branch created;
  no token leaks to logs.

### T-H5 — Local EDIT chat lane (bind model + write registry to a repo)
- An explicit "Edit (local)" chat mode that spins the ~1s local sandbox, binds the
  write registry + the bound repo root, and drives with the local GGUF model OR a
  user-selected cloud model (same working copy). Clear UI banner: "Local edit mode —
  changes stay on this device until you push."
- **Verify:** widget tests for mode entry, banner, model selection (local/cloud),
  registry binding (edit-mode → write tools present; ask-mode → still read-only).

### T-H6 — Deferred push / PR / hand-off + notify
- On reconnect, offer Push / Open PR / Hand-off-to-server-chat; fire notify on
  completion. Hand-off creates a normal server Docker chat on the pushed branch.
- **Verify:** unit tests for the reconnect→offer flow (mock connectivity), push/PR
  service calls (mock), hand-off creates a server chat on the right branch, notify
  fires once.

### T-H7 — Safety hardening + docs
- Confinement fuzz tests (traversal/symlink/abs across read+write); ensure Ask-mode
  cannot ever see write tools; document the safety model for the catalog + a user-facing
  "How local edit mode keeps your repo safe" blurb.
- **Verify:** fuzz/property tests green; a test asserting the Ask registry has zero
  mutating tools; catalog/docs updated.

### T-H8 — Auto-prefetch repo on first chat (opt-in, Wi-Fi-aware, foreground-only)
- **Goal:** make a project "just work offline" without the user remembering to tap
  "Download for offline EDIT". When the user **opens or starts a chat in a project**
  (this MUST include **synced-IDE chats** and **notification-deep-link-opened chats** —
  the same entry points the Offline Cache PRD already hydrates), automatically kick off
  the **same working-copy checkout as T-H1** for that one project, in the background
  **within the running app**.
- **Scope split (explicit — do NOT auto-download all repos):**
  - **All project *names*/list/metadata are already cached for every project** (Offline
    Cache PRD) so the user always sees their full project list offline. **This task does
    NOT change that.**
  - **Repo *files* are only prefetched for projects the user actually opens/chats in.**
    Offline, an un-prefetched project shows its name but its files/local-chat are
    inaccessible with a "Not downloaded — tap to make available offline" state. Only
    prefetched projects are truly offline-usable.
- **Setting:** `autoPrefetchReposOnFirstChat` — **default ON, Wi-Fi-only**, with a
  Settings toggle exposing: Off / Wi-Fi only (default) / Any network. Respect it on
  every trigger; never prefetch on cellular when set to Wi-Fi-only.
- **Guards (must all hold before prefetch starts):** app is **foreground**; setting
  allows it; network class matches the setting (Wi-Fi vs any); a **per-project size
  cap** + **total on-device cap** are not exceeded; repo isn't already checked out.
  A repo over the per-project cap is **skipped** and surfaced as "Too large to
  auto-download — tap to download anyway."
- **Background reality (documented):** prefetch only progresses while the app is in the
  foreground (it may continue across in-app navigation, but **not** after the app is
  killed/backgrounded long-term — OS limits, consistent with N6). If interrupted, it
  resumes on next foreground open of that project. **No promise of download-while-closed.**
- **UX:** a non-blocking inline "Making this project available offline… X%" pill on the
  project/chat view (reuses the T-L2 progress primitives — percent/speed/ETA, pause/
  cancel). Never blocks the chat — the user can chat (online) while it prefetches.
- **Verify:** unit tests for the trigger gate (foreground + setting + network-class +
  size-cap matrix → prefetch yes/no), that synced-IDE and notification-opened entry
  points fire the trigger, that an over-cap repo is skipped (not silently failed), and
  that all-project metadata caching is untouched. Widget test for the inline prefetch
  pill states. Build green both OS.

---

## 6. Hard guardrails (for Ralph)
1. **DO NOT TOUCH the server Docker lane** — online chats keep running in per-user
   JWT-isolated sandboxes. This is purely additive/opt-in.
2. **DO NOT WEAKEN Offline Ask's read-only guarantee** — its registry must remain
   physically write-incapable. The write registry is a SEPARATE thing used only in an
   explicit Edit-mode session. A test must assert Ask-mode has zero mutating tools.
3. **CONFINEMENT IS NON-NEGOTIABLE** — every read/write/run path hard-confined to the
   one bound repo root. Traversal/symlink/abs escapes rejected, fuzz-tested.
4. **REVIEW + UNDO BEFORE TRUST** — mutating tool calls STAGE diffs; pre-turn
   checkpoints; auto-apply OFF by default. The model never silently rewrites files.
5. **PER-USER ISOLATION** (AGENTS.md rule 3) — offline repo roots + local chats are
   per-user, per-project; nothing crosses users.
6. **REUSE, DON'T REBUILD** — local engine/model-download/sandbox come from Offline
   Ask; cache/SWR/connectivity from Offline Cache; review UI from the server merge
   sheet; OAuth token from the existing server lane. Don't reinvent these.
7. **FOREGROUND ONLY for v1** (N6) — no closed-app autonomous editing.
8. **BUILD SAFETY EVERY TASK** + ONE task = ONE commit; commit before branch switch.
9. **USER DOES MANUAL/ADB TESTING** — Ralph writes/runs unit+widget tests only.

---

## 7. Risks & mitigations
| Risk | Mitigation |
|---|---|
| Local model corrupts a repo | Stage-diff + per-hunk review + pre-turn checkpoint + one-tap undo (§4.4); auto-apply OFF |
| Path escape / writes outside repo | Hard confinement on read+write+run, fuzz-tested (T-H7) |
| Ask-mode accidentally gains write tools | Separate registries; test asserts Ask = zero mutating tools |
| Local git packaging pain | T-H4 picks libgit2-FFI first; fallbacks documented; auth reuses existing OAuth |
| Push conflicts after offline edits | Offer rebase/PR/hand-off-to-server-chat on reconnect; never force-push |
| Battery/thermals from local inference + git | Foreground only; time-boxed `run`; reuse Offline Ask's perf guidance |
| Scope creep into server tooling on-device | N1: heavy tooling stays server-side; hand-off path covers it |

---

## 8. Testing strategy
- Unit + widget + fuzz/property (Ralph). Manual/ADB E2E (download repo → local edit →
  review/undo → commit → reconnect → push/PR/hand-off → notify) is the **user's** job
  after ship.
- Isolation + confinement tests are first-class.
- A guard test proving Offline Ask remains read-only after this lands.

---

## 9. Definition of done
- [ ] User can **download a chosen repo for offline EDIT** (real checkout) and remove it.
- [ ] A **local EDIT chat** can read AND write within that one repo, driven by the local
      GGUF model offline or a user-chosen cloud model online.
- [ ] Every mutating action is a **reviewable staged diff** with per-hunk accept/reject,
      pre-turn checkpoint, and one-tap undo; auto-apply OFF by default.
- [ ] **Local commits** accumulate offline; on reconnect the user can **push / open PR /
      hand off to a server chat**, with a **notify** on completion.
- [ ] All read/write/run tools **hard-confined** to the bound repo root (fuzz-tested).
- [ ] **Offline Ask stays read-only** (asserted by test); **server Docker lane
      unchanged**; per-user isolation verified.
- [ ] `flutter analyze` clean; unit/widget/fuzz tests green; Sentinel pass; iOS+Android
      builds (debug+release) succeed.

---

## 10. After this PRD
With Offline Cache + Offline Ask + Free Cloud + Finish-the-Polish + THIS, the GoCode
**app feature set is complete** across online (server Docker), offline-read (Ask), and
offline-edit (hybrid) lanes. The only remaining non-app track is **commercial launch
scaffolding** (its own PRD) + the **ops flags** (reaper, GitLab env, Sentinel
multi-tenant, FCM prod keys).