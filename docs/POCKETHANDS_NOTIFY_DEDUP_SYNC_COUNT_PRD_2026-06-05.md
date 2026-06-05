---
tags: [project-doc, openhandapp, gocode, notify, dedup, ide-sync, deep-link, home, prd]
date: 2026-06-05
status: planned
issue: "GoCode — notify cross-source dedup + surface synced IDE chats on home + true project count"
origin: "Three operator-reported issues after notifications started working: (1) running Claude Code INSIDE Cursor fires TWO notifications (Cursor stop hook + Claude Stop hook); (2) synced computer chats don't appear on the home Recent-chats list and the notification deep-link opens Home instead of the chat; (3) the home greeting shows '60 projects' (first-page size) instead of the true total (~135)."
---

# PocketHands — Notify Dedup + Sync Surfacing + True Project Count PRD

> **What this is.** Three small, independent polish fixes uncovered once notifications
> were verified working end-to-end:
>
> 1. **Cross-source notify dedup** — when one agent run triggers TWO stop hooks (e.g.
>    Claude Code running *inside* Cursor → Cursor `stop` + Claude `Stop`), collapse the
>    near-identical pair into ONE notification, preferring the front IDE (Cursor).
>    Must NOT collapse genuinely different chats/sessions that finish at the same time.
> 2. **Surface synced IDE chats on home + deep-link into them** — synced computer chats
>    currently live only on the separate IDE-Chats screen and the external-push
>    deep-link routes to Home. Make them visible on the home Recent list AND make the
>    notification open the synced chat directly.
> 3. **True project count in the greeting** — the home greeting counts `repos.length`
>    of the first-page/capped home list (~60), not the user's true total (~135). Show
>    the real total.
>
> **Author convention.** Ordered, independently-shippable tasks (T-N1…T-Nn), verify +
> commit each. **User does manual/ADB testing after ship; Ralph writes/runs unit/widget
> + CLI tests per task.** Unattended-safe per the standing guardrail (defer-don't-halt).

---

## 0. Ground truth (audited 2026-06-05)

### 0A. Double notification — root cause
- `tools/gocode-notify/src/on_stop.ts` already supports a `dedupeKey`, but dedup is
  **per-process**. Cursor's `stop` hook and Claude's `Stop` hook are TWO separate
  processes (two `on-stop` invocations) when Claude runs inside Cursor — neither knows
  about the other, so both fire. (`cursor.ts` + `claude.ts` install independent hooks.)
- The server push path (`.pockethands-patches/v0/openhands/server/push/dispatcher.py`)
  sees BOTH notifications — so the **server is the reliable place to coalesce**, with a
  client-side fast-path as defence in depth (a shared local lock file in `~/.gocode/`).

### 0B. Synced chats + deep-link — root cause
- Synced transcripts upload to the server's `ExternalTranscript` table
  (`ide_chats_routes.py`; beta gate `_ide_chat_link_entitled` returns True for all).
- They are shown ONLY on the dedicated **IDE-Chats screen**
  (`lib/features/ide_chats/ide_chats_list_screen.dart`), NOT in the home "Recent chats"
  list (which reads `AppConversation`s, a different surface). → looks empty on home.
- The push service comment is explicit: **external IDE pushes route Home, not to a
  chat** — current intended behavior. A stable `external_chat_id` exists so the listener
  *could* deep-link to the read-only transcript (`external_ide_chat_screen.dart`).
- → This is a **product decision to flip**, not a crash: surface synced chats on home +
  route the deep-link into `external_ide_chat_screen`.

### 0C. "60 projects" — root cause
- `lib/features/home/home_greeting_card.dart:109` → `projectCount = repos.length`,
  where `repos` comes from `gitRepositoriesAllProvidersSearchProvider` used by the home
  body, which loads a single page (~60), not the full set.
- `git_repositories_service.dart` HAS `searchAllPages()` (full pagination) — it's just
  not used for the greeting count. NOT a cache-PRD regression; the cache layer caches
  whatever the server returned and never changed the count source.

---

## 1. Goals & non-goals

### Goals
- **G1.** When two stop hooks fire for the **same** run within a short window
  (same repo + same `kind` + ~same minute), send **ONE** notification, preferring the
  **front IDE (Cursor)** as the displayed source.
- **G2.** Synced IDE chats appear in the home "Recent chats" surface (clearly marked as
  synced/read-only), and tapping an external-IDE notification opens that synced chat
  (`external_ide_chat_screen`) instead of Home.
- **G3.** The home greeting shows the user's **true total** project count across all
  linked providers (full pagination / count), not the first-page size.

### Non-goals
- **N1.** Collapsing genuinely-different chats/sessions that happen to finish at the
  same instant (dedup MUST be content+identity scoped, not time-only).
- **N2.** Making synced chats editable/continuable beyond the existing read-only
  "Continue-in-GoCode" flow (unchanged).
- **N3.** Changing the notify schema/transport, or the beta entitlement policy.
- **N4.** Reworking pagination internals — just USE the existing `searchAllPages`/
  a count for the greeting.

---

## 2. Dedup design (the careful part — must not eat real notifications)

### 2.1 The dedup key (identity, not just time)
Two notifications are "the same run" ONLY when ALL of these match within the window:
- **repo identity** (the `repo_key`/`project` already derived per notification),
- **kind** (`finished` / `error` / etc.),
- **user** (server-side: the authed `github:<id>`),
- **window**: fired within **N seconds** of each other (default **8s**, configurable).

Source (`cursor` vs `claude_code`) is the ONLY field allowed to differ. If anything
else differs (different repo, different kind, different user), they are DISTINCT →
both fire. This makes "two genuinely different chats finishing together" safe (N1).

### 2.2 Where dedup happens — server primary, client fast-path
- **Server primary (authoritative):** in `dispatcher.py`, keep a tiny in-memory
  (per-process) LRU/TTL map keyed by `(user_id, repo_key, kind)` → last-sent timestamp
  + chosen source. On a second matching notification within the window: **suppress
  delivery** and, if the newcomer is the preferred source (Cursor) and the first was
  not, **upgrade the displayed source** (or just drop the duplicate). TTL-evict so the
  map never grows. This catches the pair regardless of client.
- **Client fast-path (defence in depth):** in `on_stop.ts`, before sending, take a
  short-lived lock file `~/.gocode/dedup/<hash>.lock` (hash = repo+kind+minute-bucket).
  If a fresh lock exists from another source, skip sending locally. Best-effort, never
  blocks the turn (PRD §0.5 style). The server still guarantees correctness if the
  client lock races.

### 2.3 Source preference
When a pair is detected, the surviving notification's displayed source is the
**front IDE** in this priority: `cursor` > `opencode` > `claude_code`. Rationale: the
user drives the front IDE; Claude/9Router is the engine inside it. (Configurable list,
defaulted as above.)

### 2.4 Subagent guard (already shipped, keep)
`SubagentStop` was already removed from Claude hooks in a prior change — keep it gone so
subagents never notify. This PRD only adds the cross-SOURCE collapse on top.

---

## 3. Task breakdown (ordered, each independently shippable)

### T-N1 — Server-side cross-source dedup in `dispatcher.py`
- Add the TTL-keyed coalescer (§2.1/§2.2): `(user_id, repo_key, kind)` window-dedup
  with source-preference (§2.3). Suppress the duplicate; prefer Cursor's label.
  Env-tunable window (`GOCODE_NOTIFY_DEDUP_WINDOW_S`, default 8).
- **Verify (server unit tests):** (a) same repo+kind+user within window from cursor
  then claude → ONE delivered, source=cursor; (b) different repo OR different kind →
  BOTH delivered; (c) outside window → BOTH delivered; (d) TTL eviction frees keys;
  (e) per-user isolation (user A's notify never dedups against user B's).

### T-N2 — Client fast-path lock in `on_stop.ts` (best-effort)
- Before `send`/`push`, attempt a short-TTL lock keyed by repo+kind+minute-bucket in
  `~/.gocode/dedup/`. If a fresh lock from another source exists, skip the local send
  and log it. Never throw; never block the turn.
- **Verify (CLI unit tests):** two simulated sources in the same bucket → second
  no-ops; different bucket → both send; stale lock (> window) → both send; lock I/O
  error → falls back to sending (fail-open, server still dedups).

### T-N3 — True project count in the greeting
- Change `home_greeting_card.dart` to display the true total: either consume a
  lightweight provider backed by `searchAllPages` (count only) across linked providers,
  or a server count endpoint if cheaper. Keep it cache-friendly (no flicker; show last
  known count while revalidating). Don't block first paint on full pagination — show the
  cached/first value, then update to the true total.
- **Verify (widget/unit tests):** greeting shows the full count once resolved; with a
  2-page fake provider the count = sum of both pages (not page 1); cached value shows
  immediately then updates; per-user/account scoping preserved.

### T-N4 — Surface synced IDE chats on home
- Include synced external transcripts in the home "Recent chats" surface, clearly
  badged (e.g. the existing IDE/source label + a "synced" / read-only marker), sorted
  by recency alongside normal chats. Tapping one opens `external_ide_chat_screen`
  (read-only), same as the IDE-Chats list does.
- **Verify (widget tests):** synced chats render in the home list with the synced
  badge; tap → external chat screen; normal chats unaffected; empty/loading states ok;
  per-account isolation (only the signed-in user's synced chats).

### T-N5 — Deep-link external-IDE notifications into the synced chat
- Update the deep-link router (`firebase_push_notification_service.dart`) so an
  external-IDE push with a valid `external_chat_id` routes to `external_ide_chat_screen`
  for that transcript INSTEAD of Home. Preserve existing suppression rules (PRD §9) and
  the GoCode-vs-IDE routing for non-external pushes (those are unchanged).
- **Verify (unit tests):** an external-IDE push with `external_chat_id` produces a
  route to the external chat screen; a normal GoCode push still routes to its
  conversation; a malformed/missing id still safely falls back to Home (no crash).

---

## 4. Hard guardrails (for Ralph)
1. **DEDUP MUST BE IDENTITY-SCOPED, NOT TIME-ONLY** (§2.1). Never collapse two
   notifications unless repo + kind + user all match within the window; source is the
   only field allowed to differ. A test MUST prove two different chats finishing
   together both fire (N1). This is the highest-risk part — get the key right.
2. **NEVER BLOCK THE AGENT'S TURN** — the client fast-path (T-N2) is best-effort,
   fail-open (on any lock/IO error, SEND; the server still dedups). Matches the
   existing `on_stop.ts` "never throw, exit 0" contract.
3. **SERVER IS AUTHORITATIVE** — correctness lives in `dispatcher.py` (T-N1); the
   client lock is only an optimization. If they disagree, the server wins.
4. **PER-USER ISOLATION** (AGENTS.md rule 3) — the dedup map is keyed by `github:<id>`;
   user A's notifications NEVER dedup against user B's. Synced-chat surfacing shows only
   the signed-in account's transcripts.
5. **DON'T REGRESS WORKING NOTIFICATIONS** — single-source notifications (Cursor only,
   Claude only, OpenCode only) must behave EXACTLY as today. Subagent suppression stays.
6. **GREETING COUNT MUST NOT FLICKER OR BLOCK PAINT** (T-N3) — show cached/first value
   immediately, update to the true total when resolved (reuse the no-flicker SWR
   pattern the cache PRD established).
7. **OVERLAY DISCIPLINE** — server change is an overlay edit under
   `.pockethands-patches/v0/openhands/server/push/dispatcher.py` (runbook §2.5), baked
   at image build. The CLI change is in `tools/gocode-notify/` (publish on the next
   release). BUILD SAFETY each task; ONE task = ONE commit.
8. **UNATTENDED-SAFE** — per the standing guardrail: if anything tempts you to stop and
   ask, make the smallest safe choice, log a `.ralph/tracker.md` note, and continue.
9. **USER DOES MANUAL/ADB TESTING** — Ralph writes/runs unit/widget/CLI tests only.

---

## 5. Risks & mitigations
| Risk | Mitigation |
|---|---|
| Dedup eats a real (distinct) notification | Identity-scoped key (repo+kind+user); N1 test proves two different chats both fire |
| Client lock races / fails | Fail-open: on any error SEND; server is authoritative |
| Dedup map grows unbounded | TTL eviction; small LRU cap |
| Cross-user dedup leak | Key includes `github:<id>`; isolation test |
| Greeting count slow → blocks UI | SWR: cached value first, true total async; never blocks paint |
| Surfacing synced chats confuses normal-chat UX | Clear synced/read-only badge; tap → read-only external screen only |
| Deep-link change breaks normal routing | Only external-IDE pushes with `external_chat_id` reroute; everything else unchanged; malformed → Home fallback |

---

## 6. Testing strategy
- Server unit (dispatcher dedup), CLI unit (lock fast-path), Flutter widget/unit
  (greeting count, home synced surfacing, deep-link routing). No live network.
- Manual E2E (the user, after ship): run Claude-in-Cursor → expect ONE notification
  labelled Cursor; sync a computer chat → see it on home + tap notification opens it;
  confirm the greeting shows the true project total.

---

## 7. Definition of done
- [ ] Claude-running-inside-Cursor produces **ONE** notification (source = Cursor);
      two genuinely different chats finishing together still produce **two**.
- [ ] Single-source notifications (Cursor / Claude / OpenCode alone) unchanged;
      subagents still never notify.
- [ ] Synced IDE chats appear on the **home** Recent list (badged read-only) and the
      external-IDE notification **deep-links into the synced chat**, not Home.
- [ ] The home greeting shows the **true total** project count across linked providers
      (no flicker, no paint block).
- [ ] Per-user isolation verified (dedup + synced surfacing); `flutter analyze` clean;
      unit/widget/CLI tests green; Sentinel pass (best-effort); iOS+Android builds
      (debug+release) succeed.
- [ ] CLI change noted for the next `@trygocode/notify` publish; server change is an
      overlay baked at image build (operator rebuild step noted in the tracker).

---

## 8. Operator tail (NOT Ralph)
- Publish the updated `@trygocode/notify` (CLI fast-path) to npm.
- Rebuild + redeploy the server image to ship the `dispatcher.py` dedup overlay
  (runbook §2.5).
- (Both are normal release steps; Ralph's code lands first, behind these deploys.)