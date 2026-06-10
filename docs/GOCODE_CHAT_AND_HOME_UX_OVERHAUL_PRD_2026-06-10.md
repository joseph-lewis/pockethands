---
tags: [project-doc, openhandapp, gocode, chat, home, queue, git, ux, flutter, prd]
date: 2026-06-10
status: planned
---

# GoCode — Chat Scroll + Queue Banner + New-Chat Flow + Local-First Git (PRD)

**Codename:** `GOCODE_CHAT_HOME_UX`
**Author:** Claude for Joseph
**Date:** 2026-06-10
**Target loop:** Ralph (queueable, claude-tmux runner)
**Status:** Ready to queue
**Test device:** Android emulator-5554 (already logged in)

---

## 0. TL;DR for the runner

A batch of carefully-brainstormed UX improvements to the GoCode/PocketHands
Flutter client. **Seven** deliverables, each independently testable:

1. **Chat opens at the BOTTOM** — opening a synced chat (synced from Cursor)
   OR continuing/resuming any old chat currently starts scrolled to the
   *top* (oldest message). Make it start at the *bottom* (newest message,
   "where we left off"). Applies to the live chat AND the read-only
   synced-IDE viewer.

2. **Questions polish (mostly already done)** — the agent-question →
   user-answer flow is ALREADY fully implemented (`QuestionCard` + models +
   submit service). This PRD only adds light polish: auto-scroll an
   unanswered question into view + a "pending question" affordance. Do NOT
   rebuild the question system.

3. **Queued-message banner** — a sleek, obvious banner that runs along the
   top of the message input bar showing how many messages are queued. Tap
   to expand (takes as much vertical space as it needs up to a cap, with
   scroll; ~30% screen if only one). Stays visible + usable even when the
   keyboard is open. Appends live as the user queues more.

4. **Home "New chat" button** — starting a chat today is unintuitive (you
   must drill into a project first). Add a prominent "New" affordance on the
   home page (below the search bar, above the recent-chats list).

5. **New-chat picker page** — tapping "New" opens a page: search bar at top
   → a **"New Project"** row that ALWAYS stays visible (even when a search
   filter excludes it) → the user's projects sorted most-recently-changed
   (reuse existing home recency logic). Tapping a project opens a new chat
   under that project/branch.

6. **Local-first new project + on-demand remote creation** — picking
   "New Project" starts a chat with NO git repo yet → drop the user into a
   **LOCAL git repo** they can work in freely. Push is HIDDEN until files
   exist. Pull is HIDDEN until a real remote exists. When the user taps Push
   (or tells the AI to push), prompt for a project name (sleek dialog),
   then auto-create the repo on GitHub/GitLab using their linked account and
   push. If BOTH github+gitlab are linked, show a bottom-drawer provider
   selector first. Never allow pushing an empty project.

7. **Home redesign for the bare/new-user state** — remove the Projects
   *section* from the home BODY (keep the Projects *tab* in the bottom nav,
   and keep the old project→new-chat path working). For new users with no
   chats, show an inviting empty state (a big "Start new chat" CTA, or a
   "Set up Notify" CTA for notify-only users). Once chats exist, the home
   looks as it does today (minus the Projects section).

**Scope:** Flutter client is the bulk. Two new server endpoints are needed
for deliverable 6 (repo-create + local-repo-init/remote-add) under the
overlay `.pockethands-patches/v0/openhands/server/routes/git_ops.py`
neighbourhood. Everything else is client-only. No changes to auth, Ralph,
or the question/answer system beyond polish.

---

## 1. Ground truth — current code (verified 2026-06-10)

These were mapped by reading the tree; build against them, don't assume.

### 1.1 Chat scroll
- `pockethands/lib/features/conversations/chat_screen.dart`
  - `_MessageList` (≈ line 3756) is a plain `ListView.separated` —
    **no `ScrollController`, no `reverse:`, no `initialScrollOffset`**.
    Items render index `0…n` oldest→newest, so newest is off-screen at the
    bottom and the view opens at the TOP.
  - Messages assembled in `_ChatScreenState._body` (≈ 1232) → handed to
    `_MessageList` (≈ 1255). Chronological order (server `sort_order=TIMESTAMP`,
    merged flat-append in `_mergeEvents` ≈ 802).
  - `initState` (≈ 891) does push-subscribe + sandbox warm only; NO scroll
    positioning anywhere.
  - `newChatHandoff != null` ⇒ brand-new chat; `== null` ⇒ opening an
    existing (synced OR resumed) chat. Both render the same `_MessageList`,
    so ONE fix covers both.
- `pockethands/lib/features/ide_chats/external_ide_chat_screen.dart`
  - Read-only synced-IDE transcript viewer. Message list `ListView.builder`
    (≈ line 213, key `ide_chat_message_list`) — same problem, opens at top.

### 1.2 Questions (ALREADY IMPLEMENTED — do not rebuild)
- `pockethands/lib/services/structured_questions.dart` — models:
  `Question` (≈127, `multiSelect`, `options`, `allowOther`),
  `QuestionRound` (≈205), `Answer` (≈276), `AnswerRound` (≈332),
  `QuestionOrigin` enum (≈49: agent_clarify / ralph_synthesis / ralph_inloop).
- `pockethands/lib/features/conversations/question_card.dart` —
  `QuestionCard` renders single-select radios / multi-select checkboxes +
  always-present free-text "Other" row; `_submit` (≈167) → `onSubmit`.
- `pockethands/lib/features/conversations/event.dart` — `questionRound`
  field (≈141), `isQuestionRound` (≈145), `_extractQuestionRound` (≈279).
- `pockethands/lib/features/conversations/answer_round_service.dart` —
  `AnswerRoundService.submit` (≈57) → `POST /api/v1/conversation/{id}/answer-round`.
- Rendered inline in `_MessageList.itemBuilder` (chat_screen.dart ≈ 3776).
- Server overlay: `.pockethands-patches/v0/openhands/server/questions/`.

### 1.3 Queue (pending messages)
- Server-backed: `POST/DELETE /api/v1/conversations/{id}/pending-messages`
  (max 10). Service `pockethands/lib/services/pending_messages_service.dart`
  (`PendingMessagesService.enqueue` ≈125, `clearAll` ≈202).
- Local mirror in `ChatEventsState.pending` (List<ConversationEvent>):
  `addPendingMessage` (≈252), `removePending` (≈276), `reorderPending` (≈311),
  `editPending` (≈325), `deletePending` (≈338), `_resyncPendingQueue` (≈346).
  `kPendingMessagesLimit = 10` (chat_screen.dart ≈109).
- Pure transforms: `pockethands/lib/features/conversations/pending_queue_ops.dart`
  (`PendingQueueOps.move/editText/removeById/sendTexts`).
- Offline outbox (separate): `outbox_repository.dart` / `outbox_flusher.dart`,
  folded into the same `pending` list with `isOffline=true`.
- CURRENT UI: `PendingMessagesBar` (chat_screen.dart ≈3480), mounted in the
  chat body Column (≈1202) **only `if (s.pending.isNotEmpty)`** — it
  DISAPPEARS when empty. Header "N queued — agent is busy", horizontal
  `ReorderableListView` of `_PendingChip` (≈3580), tap-edit
  (`_EditPendingDialog` ≈3706), ×-delete.
- Project chat rows show `_QueuedBadge` "N queued" (project_detail_screen.dart ≈392).
- Composer: `Composer` (chat_screen.dart ≈2239); input Row ≈3123-3257;
  the composer owns the keyboard inset padding (`MediaQuery.viewInsets.bottom`
  ≈3007), so anything mounted ABOVE it in the body Column (≈1168-1223) stays
  pinned above the keyboard.
- The "↓ Pull / ↑ Push" affordances above the composer are the **GitBar**
  (`git_bar.dart` `GitBar`, wired by `git_bar_host.dart` `GitBarHost`,
  mounted chat_screen.dart ≈1220) — NOT the queue.

### 1.4 Home page
- `pockethands/lib/features/home/home_screen.dart` — `HomeScreen` (≈168).
  Body Column (≈243): `PushPermissionBanner`, `NotifyHomeSetupCard`,
  `HomeGreetingCard` (≈260), `HomeRalphStrip` (≈266), `HomeSearchBar` (≈271),
  `Expanded(HomeBody())` (≈272). Bottom `NavigationBar` (≈285): Home(0),
  **Projects(1)**→`ProjectListScreen`, Autopilot(2)→`ActiveRunsScreen`,
  Settings(3). NO FAB, NO new-chat action.
- `pockethands/lib/features/home/home_body.dart` — `HomeBody` (≈164).
  `_RecentAndProjects` (≈983) renders "Recent chats (N)" collapsible section
  (`_SectionHeader` ≈1011, toggle `home-recents-toggle` ≈1016) + "Projects"
  section (`_SectionHeader` ≈1066 with "Browse all" ≈1069, rows capped
  `kHomeProjectsCap=8`). `_RecentChatRow` onTap→`ChatScreen` (≈1189);
  `_ProjectRow` onTap→`ProjectDetailScreen` (≈1491).
  Recency sort: `_HomeContent._sortReposByRecency` (≈938) — repos with a
  recent chat float to top (newest first), rest keep server pushed-desc.
- Starting a new chat TODAY (only path): Home → tap project → `ProjectDetailScreen`
  FAB (`project-detail-new-chat-fab`, project_detail_screen.dart ≈111) →
  `NewChatScreen` (new_chat/new_chat_screen.dart ≈406) with `repo`+`gitProvider`.
  Branch pick: `showNewChatBranchPicker` (≈704). Launch ⇒ `NewChatHandoff` (≈650).
  **`NewChatScreen` REQUIRES a repo today** — a Home-level New button needs a
  repo picker first (that's deliverable 5).

### 1.5 Git push/pull + providers
- `pockethands/lib/services/git_ops_api.dart` — `GitOpsApi` (≈414):
  `pull` (≈422), `push` (≈434, ff-only never --force), `diff`, `merge`,
  `pullRequest`, `branchesSearch`, conflict ops. `not_a_repo` reason ≈120.
- GitBar enabled only when `hasRepo && !busy`; `hasRepo` from
  `conversationRepoIdentityProvider`. No-repo ⇒ greyed + tooltip.
- Provider sign-in state: `linkedProvidersControllerProvider`
  (linked_providers_controller.dart ≈202) ← `GET /api/v1/auth/linked-providers`.
  `LinkedProvider.kind` ∈ {github, gitlab}; github always present once
  signed-in, gitlab only after OAuth link. `homeLinkedProviderKinds(ref)`
  (home_body.dart ≈748).
- **NO repo-creation flow anywhere (client OR server overlay). NO local-git /
  no-remote handling anywhere.** Both are GREENFIELD.
- Server overlay git routes: `.pockethands-patches/v0/openhands/server/routes/git_ops.py`
  has pull/push/merge/pull-request only — NO repo-create / remote-add / init.

---

## 2. Feature specs

### 2.1 — Chat opens at the BOTTOM (deliverable 1)

**Goal:** Opening a synced chat OR continuing an old chat lands on the
NEWEST message ("where we left off"), not the oldest.

**Behaviour:**
- On first open of a chat that has existing messages, the message list is
  scrolled to the bottom (newest) BEFORE the first frame is visible to the
  user (no visible jump from top→bottom if avoidable).
- After initial positioning, if the user is already near the bottom and a
  new message arrives (poll), auto-stick to the bottom. If the user has
  scrolled UP to read history, do NOT yank them back down on new messages
  (respect manual scroll — standard chat behaviour).
- Applies to BOTH:
  - the live chat `_MessageList` (chat_screen.dart ≈3756), and
  - the read-only synced-IDE viewer `external_ide_chat_screen.dart` (≈213).
- A brand-new chat (`newChatHandoff != null`) with no prior messages is
  unaffected (nothing to scroll).

**Implementation guidance (pick the robust path):**
- Preferred: convert `_MessageList` to a `ConsumerStatefulWidget`, attach a
  `ScrollController`, and in a one-shot post-frame callback after first
  layout `jumpTo(position.maxScrollExtent)`. Guard with a `_didInitialJump`
  bool so later polls don't fight the user. Add a "stick to bottom only when
  near bottom" check for new-message auto-scroll.
- Acceptable alternative: `reverse: true` on the ListView with reversed
  index mapping (offset 0 = bottom). Either is fine; the controller approach
  gives a cleaner new-message hook.
- Do the same for `external_ide_chat_screen.dart`.

**Acceptance criteria:**
- [ ] Opening an existing chat with ≥2 screens of messages shows the NEWEST
      message at the bottom of the viewport on open (not the oldest at top).
- [ ] Resuming/continuing an old chat opens at the bottom.
- [ ] Opening a synced-from-IDE transcript (`external_ide_chat_screen`)
      opens at the bottom.
- [ ] Scrolling up to read history and then a new message arriving does NOT
      force-scroll the user back to the bottom.
- [ ] When the user IS at the bottom, a new message auto-sticks to bottom.
- [ ] A brand-new empty chat opens normally (no errors, no jump).
- [ ] No regression to the question card, pending bar, or composer.

### 2.2 — Questions polish (deliverable 2 — LIGHT, do not rebuild)

**Goal:** The question/answer system already works. Add only:
- When an unanswered `QuestionCard` is present in the transcript on open (or
  arrives via poll), auto-scroll it into view so the user notices it.
- A subtle "pending question" affordance: e.g. a small badge/indicator on
  the chat (and optionally on the chat row in lists) when there is an
  unanswered question round. Reuse `isQuestionRound` / round state.

**Explicitly OUT of scope:** redesigning `QuestionCard`, the models, the
answer service, or the server question router. They ship and work.

**Acceptance criteria:**
- [ ] An unanswered question card is scrolled into view when the chat opens
      (works WITH deliverable 2.1 — bottom-anchoring should not hide a
      question that's above the latest messages; the pending question wins
      the scroll target if one is unanswered).
- [ ] A "pending question" indicator appears while a round is unanswered and
      clears once answered.
- [ ] Answering still works exactly as before (no regression to submit /
      optimistic echo / 401-403-404 handling).

### 2.3 — Queued-message banner (deliverable 3)

**Goal:** A sleek, obvious banner along the TOP of the message input bar
showing the queued-message count, expandable, keyboard-safe.

**Behaviour:**
- A slim **collapsed banner** sits directly above the composer showing the
  count, e.g. "▾ 3 queued" with a clear, tappable affordance. It is visually
  distinct but tasteful (a thin pill/bar, not a heavy block).
- The banner stays visible and usable **even when the keyboard is open**
  (mount it in the chat body Column ABOVE `Composer`, which owns the
  viewInsets padding — see §1.3).
- **Tap to expand:** expands upward from the top of the input bar to show the
  queued messages. Height = as much as it needs, but capped (≈60-70% of
  screen) and SCROLLABLE beyond that. If only ONE message is queued, the
  expanded panel is small (~30% screen feel — size to content, not forced).
- Expanded view shows each queued message with the existing affordances:
  drag-reorder, tap-to-edit, ×-delete (reuse `PendingMessagesBar`'s
  `_PendingChip` / `_EditPendingDialog` / reorder/edit/delete handlers —
  do NOT duplicate the logic).
- **Appends live:** when the user queues another message (composer send while
  agent busy), the count increments and the new message appends to the
  expanded list with a subtle animation.
- Tapping the banner again (or a collapse affordance / tapping outside the
  expanded area) collapses it.
- Distinguish offline-queued ("will send on reconnect") vs busy-queued
  ("agent is busy") in the header text, as `PendingMessagesBar` does today.

**Relationship to existing `PendingMessagesBar`:** Replace/upgrade the
current always-horizontal bar with this collapse/expand banner, OR refactor
`PendingMessagesBar` into the collapsed+expanded banner. Keep all existing
queue operations working. The banner should still self-hide when the queue
is genuinely empty (count 0 → no banner), but when ≥1 it must be the sleek
collapsed pill described above.

**Acceptance criteria:**
- [ ] With ≥1 queued message, a slim count banner shows above the composer.
- [ ] The banner remains visible and tappable while the keyboard is open.
- [ ] Tapping expands it upward; one queued message → small panel; many →
      grows to a cap then scrolls.
- [ ] Queuing another message while expanded appends it live + increments
      the count.
- [ ] Reorder / edit / delete of queued messages still work from the
      expanded view.
- [ ] Offline-queued vs agent-busy-queued is distinguishable in the header.
- [ ] Empty queue → no banner. No layout jump when the keyboard toggles.

### 2.4 — Home "New chat" button (deliverable 4)

**Goal:** Make starting a chat obvious from Home.

**Behaviour:**
- Add a prominent **"New" button** on the home page, positioned **below the
  search bar and above the recent-chats list** (insert in `home_screen.dart`
  body Column between `HomeSearchBar` ≈271 and `Expanded(HomeBody)` ≈272, OR
  as the first row inside `HomeBody`'s `_RecentAndProjects` above the
  "Recent chats" section — choose whichever gives the cleaner layout; it must
  render BELOW search and ABOVE the list).
- Styled as an inviting primary action (e.g. a full-width filled button or a
  pill with a "+" icon and "New chat" label). Tasteful, matches app theme.
- Tapping it opens the **New-chat picker page** (deliverable 5).

**Acceptance criteria:**
- [ ] A clearly-labelled "New" / "New chat" button is visible on Home,
      below the search bar and above the recent-chats list.
- [ ] Tapping it navigates to the new-chat picker page (2.5).
- [ ] It is keyboard/scroll friendly and matches the app's visual style.

### 2.5 — New-chat picker page (deliverable 5)

**Goal:** A dedicated page to choose what to start a chat under.

**Layout (top → bottom):**
1. A **search bar** at the top (filters the project list below).
2. A **"New Project"** row that ALWAYS remains visible — even when the
   current search filter matches nothing else, "New Project" stays. (It is
   not filtered out by search.)
3. A **list of the user's projects**, sorted **most-recently-changed**
   (reuse the existing home recency logic `_sortReposByRecency` /
   `homeLinkedProviderKinds` + the repo search providers — do not invent a
   new sort).

**Behaviour:**
- Tapping a **project** → opens a NEW chat under that project (carry
  `repo` + `gitProvider`, reuse the existing `NewChatScreen` /
  `NewChatHandoff` + branch picker path). This is the existing flow, just
  reached from the new picker.
- Tapping **"New Project"** → starts the **local-first new project** flow
  (deliverable 6): create a new chat with NO repo, drop the user into a
  local git repo.
- Nice empty/loading states; fast; matches app theme. Good UI/UX — this is a
  primary surface.

**Acceptance criteria:**
- [ ] Page shows: search bar (top), "New Project" row (always visible),
      then projects sorted most-recently-changed.
- [ ] Typing a query that matches no project still shows "New Project".
- [ ] Tapping a project opens a new chat under it (branch picker works).
- [ ] Tapping "New Project" enters the local-first flow (2.6).
- [ ] Project sort matches the home page's recency ordering.

### 2.6 — Local-first new project + on-demand remote creation (deliverable 6)

**This is the heaviest deliverable. Client + server.**

**Flow:**
1. User taps "New Project" (2.5) → a new chat is created with **no git
   repository**. Immediately drop the user into a **LOCAL git repo**
   (server-side: init a working dir + `git init` in the conversation's
   sandbox so the agent + user can create/edit files freely). The chat works
   normally; the agent can create files.
2. **Push button is HIDDEN until files exist.** While the local repo has no
   committed/working files, do not show Push (or show it disabled — prefer
   HIDDEN per the brief). Pull button is HIDDEN until a real remote exists.
   (Today GitBar greys Pull/Push when `!hasRepo`; extend GitBar/GitBarHost so
   the local-no-remote state HIDES Push-until-files and HIDES Pull-until-remote.)
3. When the user taps **Push** (or tells the AI to push):
   - If the project has no remote yet → prompt for a **project name** in a
     sleek dialog. (Open question O1: auto-generate a default name to
     pre-fill — see §4.) Validate the name (non-empty, valid repo slug
     chars; show inline error otherwise).
   - **Provider selection:** read `linkedProvidersControllerProvider`.
     - If only ONE of github/gitlab is linked → use it silently.
     - If BOTH are linked → show a **bottom-drawer selector** to pick GitHub
       vs GitLab for repo creation.
   - **Auto-create the remote repo** under the chosen provider/account with
     the given name (NEW server endpoint), set it as the conversation's
     remote (`git remote add` + initial branch), then **push**.
   - All automatic from there — the user does nothing else.
4. **Never allow pushing an empty project.** If there are no files
   created/committed, the Push button is not available (hidden). Enforce
   client-side (hide) AND server-side (reject create+push with no content).

**Server work (overlay, new endpoints near git_ops.py):**
- `POST /api/v1/git/local-init` (or fold into conversation create): ensure a
  local git repo exists in the sandbox for a no-repo conversation.
- `POST /api/v1/git/create-remote` — body: `{name, provider}` →
  create the repo via the user's GitHub/GitLab token (server already holds
  per-user provider creds), `git remote add origin <url>`, set upstream,
  push current branch. Reject if the working tree has no files. Return the
  new repo identity so the client updates `conversationRepoIdentityProvider`.
- Respect per-user isolation (AGENTS.md rule 3) — only ever act in the
  requesting user's sandbox with the requesting user's token.

**Client work:**
- New service method(s) in/near `git_ops_api.dart`: `createRemote`,
  `localInit`.
- Sleek **name dialog** + validation.
- **Bottom-drawer provider selector** (reuse linked-provider state).
- GitBar/GitBarHost visibility logic: Push hidden until files; Pull hidden
  until remote; after successful create → normal push/pull appear.
- After create+push, refresh repo identity so the chat now shows as a real
  remote repo.

**Acceptance criteria:**
- [ ] Tapping "New Project" opens a working chat with a local repo and no
      remote; the agent can create files in it.
- [ ] Push is hidden while the project has no files; appears once files exist.
- [ ] Pull is hidden until a remote exists.
- [ ] Tapping Push on a no-remote project prompts for a name (sleek dialog,
      validated).
- [ ] Only-github-linked → no provider drawer (uses github); only-gitlab →
      uses gitlab; BOTH linked → bottom-drawer selector appears.
- [ ] After name+provider, the remote repo is auto-created and the project is
      pushed; the chat then shows as a normal remote repo (push/pull work).
- [ ] Pushing an empty project is impossible (button hidden + server rejects).
- [ ] Telling the AI to push triggers the same name→provider→create→push path.
- [ ] Per-user isolation respected (no cross-user repo/token leakage).

### 2.7 — Home redesign for bare/new-user state (deliverable 7)

**Goal:** With the new-chat picker (2.5) as the primary entry, the Projects
*section* is no longer needed in the home BODY. Make the home inviting for
new users and clean for existing users.

**Behaviour:**
- **Remove the "Projects" section from the home BODY** (`home_body.dart`
  `_RecentAndProjects` — drop the Projects `_SectionHeader` ≈1066, the
  project rows, and "Browse all"/`_BrowseAllProjectsRow`). Recent chats stay.
- **KEEP the Projects TAB** in the bottom nav (index 1 → `ProjectListScreen`)
  — unchanged. The old project→FAB→new-chat path STILL works.
- **New-user empty state (no chats):** show an inviting empty home — a large,
  friendly **"Start new chat"** CTA (opens the picker, 2.5). If the user
  looks like a notify-only user (or has no chats AND notify not set up),
  ALSO offer a **"Set up Notify"** CTA so they can quickly configure notify
  (reuse `NotifyHomeSetupCard` / the notify setup flow). Both CTAs tasteful
  and centered; this screen should feel welcoming, not empty/broken.
- **Existing-user state (has chats):** home looks essentially as it does
  today — greeting, Ralph strip, search, recent chats — **minus the Projects
  section**. The "New" button (2.4) is present.

**Acceptance criteria:**
- [ ] The Projects section no longer appears in the home body.
- [ ] The Projects tab (bottom nav) still works and lists projects.
- [ ] Starting a chat via the old project→FAB path still works.
- [ ] New user with zero chats sees an inviting empty state with a
      "Start new chat" CTA (and a "Set up Notify" CTA when notify isn't set up).
- [ ] Existing user sees the normal home (recent chats + search + "New"),
      with NO Projects section.
- [ ] No regressions to greeting, Ralph strip, search, or notify cards.

---

## 3. Hard gates / project rules (bake into guardrails.md)

1. **Do NOT rebuild the question/answer system.** It is complete
   (`QuestionCard`, `structured_questions.dart`, `answer_round_service.dart`).
   Deliverable 2 is polish ONLY (scroll-into-view + pending indicator).
2. **Reuse existing queue ops** (`PendingQueueOps`, the `addPending/edit/
   reorder/delete` handlers). The banner is a UI refactor, not new queue logic.
3. **Reuse existing recency sort** (`_sortReposByRecency`) and linked-provider
   state (`linkedProvidersControllerProvider`) — do not reimplement.
4. **Per-user isolation is non-negotiable** (AGENTS.md rule 3). Server repo
   creation acts only in the requesting user's sandbox with their own token.
5. **Never push an empty project** — enforce client (hide button) AND server
   (reject). Never `git push --force`.
6. **Server overlay discipline** (AGENTS.md rule 1 + §2.5): author server
   `.py` under `.pockethands-patches/v0/openhands/...`; they bake into the
   Docker image at build. New endpoints go near `git_ops.py`. The loop should
   NOT attempt the production Docker rebuild itself — author + commit the
   overlay, write the deploy step as a task note, and surface that the image
   rebuild is an operator step (it touches the live multi-user server).
7. **Branch hygiene:** GitBar push is fast-forward-only; never force.
8. **Commit overlay + generated files BEFORE any branch switch** (AGENTS.md
   rule 5 — Ralph stash/pop can drop uncommitted work).

## 4. Open questions (oracle should resolve with safe defaults)

- **O1 — Auto-generate repo name?** When the user pushes a no-remote project,
  do we (a) always prompt for a name (sleek dialog), or (b) pre-fill the
  dialog with an auto-generated name (e.g. from the chat title/first prompt)
  that the user can edit? RECOMMENDED: (b) — pre-fill with a sanitized
  slug derived from the chat title, fully editable, with validation. Always
  show the dialog so the user confirms.
- **O2 — Banner expand cap.** Exact max height for the expanded queue panel.
  RECOMMENDED: min(content height, ~65% of screen), scroll beyond.
- **O3 — Local repo sandbox semantics.** Whether "local git repo" means a
  real `git init` in the conversation sandbox (preferred) vs a purely
  client-side staging area. RECOMMENDED: real `git init` in the sandbox so
  the agent's file ops are real and `create-remote` can just add origin +
  push. Confirm the sandbox lifecycle supports a no-repo conversation.
- **O4 — "Set up Notify" CTA trigger.** Show it for ALL zero-chat users, or
  only when notify is not yet configured? RECOMMENDED: show "Start new chat"
  always in the empty state; show "Set up Notify" additionally only when
  notify isn't configured yet.

## 5. Testing (emulator-5554, already logged in)

Test everything reachable WITHOUT human blockers. After each deliverable,
exercise it on emulator-5554 via the Marionette MCP (Flutter native) or by
driving the running app. Capture screenshots into
`docs/test-reports/screenshots/` and note results.

- **Reachable without blockers:** chat scroll-to-bottom (open an existing
  chat), question card scroll-into-view (if a chat with a question exists),
  queued banner collapse/expand (queue messages while agent busy), Home "New"
  button + picker page navigation, home empty-state rendering, GitBar
  visibility transitions (no-repo vs repo).
- **May be human/operator-blocked:** the actual remote repo creation +
  push (needs live GitHub/GitLab tokens + the server overlay rebuilt/deployed).
  For these, verify the CLIENT flow up to the API call (dialog, provider
  drawer, validation, button hide/show) and the SERVER endpoint via unit
  tests; mark the end-to-end live push as operator-verified if the overlay
  isn't yet rebuilt on WSL. Do NOT block the loop on the rebuild.

Gates: `flutter analyze` (no new errors) + `flutter test` (all pass) + add
widget tests for each new widget (new-chat picker, queued banner expand,
GitBar visibility states, name dialog validation, provider drawer).

## 6. Out of scope

- Redesigning the question card / answer models / question server router.
- Changing the offline outbox mechanism (only surface it in the banner).
- Any auth/OAuth changes (reuse linked-provider state as-is).
- Multi-repo / monorepo handling in one chat.
- The production Docker image rebuild itself (operator step; author+commit
  the overlay and note the deploy).
