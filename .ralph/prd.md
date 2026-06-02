---
tags: [project-doc, openhandapp, gocode, home, ux, search, flutter, prd]
date: 2026-06-01
status: planned
---

# GoCode — Home Screen UX Overhaul + Smart AI Search (PRD)

**Codename:** `GOCODE_HOME_UX`
**Author:** Claude for Joseph
**Date:** 2026-06-01
**Target loop:** Ralph (queueable)
**Status:** Ready to queue

---

## 0. TL;DR for the runner

The GoCode home screen is a rigid 50/50 two-pane split (recent chats on
top, projects below) with no search, no collapsibility, and no
information hierarchy. It looks awkward when either pane has very few or
very many items, and there is no way to find a specific chat or project
without scrolling.

This PRD ships a **complete home screen redesign** in two layers:

1. **Layout overhaul** — a scrollable single-column page with a proper
   visual hierarchy: greeting header, Ralph status strip (if active),
   collapsible "Recent chats" section, and a "Projects" section below. A
   bottom nav bar replaces the top-bar icon cluster.

2. **Smart search** — a single search bar at the top of the home page.
   Typing filters both chats and projects locally with fuzzy matching
   (handles "Busminder Driver" → "driver-busminder-flutter"). If no local
   match is found the app falls back to an **AI-powered semantic search**:
   it asks the server to summarise the user's recent chat titles/prompts
   and picks the best match, then auto-navigates to it. Red snackbar if
   nothing matches even after AI search.

**Scope:** Flutter client only + one lightweight server endpoint
(`GET /api/v1/conversations/search?q=…`) for AI-powered chat search.
The fuzzy/local search for projects and the basic chat-title filter are
pure client-side. No backend changes to Ralph, auth, or the existing
REST API surface beyond the one new endpoint.

---

## 1. Context — what's wrong with the current layout

Reading `home_body.dart` and `home_screen.dart`:

- **50/50 `Expanded` split** — when the user has 25 recent chats and 3
  projects the chat pane wastes half the screen and the projects pane is
  half-empty. The reverse is equally bad.
- **No search** — the only way to find a chat is to scroll through up to
  25 items. Projects have a "Browse all" button that goes to a separate
  full-page list with no search either.
- **Section headers are generic** — "Recent chats" / "Projects" with no
  context about when things were last active.
- **No greeting / personalisation** — the page opens cold with no sense
  of the user's current work context.
- **App bar is over-crowded** — Projects + Settings + Avatar icons at the
  top right alongside the wordmark compete for attention. Moving Projects
  to a bottom nav makes the top bar breathe.
- **Ralph status lives only on the project detail screen** — users who run
  Ralph loops have no glanceable progress on the home page.

---

## 2. New layout spec

### 2.1 Overall structure

```
┌─── AppBar ──────────────────────────────────────────────────────────┐
│  ● [GoCode wordmark]          [Search 🔍] [Settings ⚙] [Avatar]    │
└─────────────────────────────────────────────────────────────────────┘
┌─── Body (single scrollable column) ─────────────────────────────────┐
│  ┌──────────────────────────────────────────────────────────────┐   │
│  │  Greeting: "Good morning, @joseph ☀️"                         │   │
│  │  Subline:  "3 chats active · 2 projects"                     │   │
│  └──────────────────────────────────────────────────────────────┘   │
│                                                                      │
│  [Ralph status strip — only if loop running] ← from RalphStatusTile │
│                                                                      │
│  ───── Recent chats  ▾ ──────────────────────────────── [See all]  │
│  (collapsible section; shows last 5 by default, expandable to 25)   │
│  [chat row] [chat row] [chat row] [chat row] [chat row]             │
│  [+ Show 20 more]  (if >5 chats)                                   │
│                                                                      │
│  ───── Projects  ▾ ──────────────────────────────────── [Browse]   │
│  (shows all recency-sorted repos; same as before)                   │
│  [project row] [project row] ...                                    │
│                                                                      │
└─────────────────────────────────────────────────────────────────────┘
┌─── BottomNavigationBar ─────────────────────────────────────────────┐
│   🏠 Home  |  📁 Projects  |  🤖 Ralph  |  ⚙ Settings             │
└─────────────────────────────────────────────────────────────────────┘
```

### 2.2 App bar changes

| Before | After |
|---|---|
| GoCode wordmark | GoCode wordmark (unchanged) |
| Status dot (leading) | Status dot (leading, unchanged) |
| Projects icon button | **REMOVED** — now in bottom nav |
| Settings icon button | **KEPT** — top right (one tap to settings is still good) |
| Avatar | **KEPT** — top right |
| *(no search)* | **Search icon button** → opens search bar inline |

Remove the `Projects` `IconButton` from the app bar actions. It moves to
the bottom nav bar (§2.4).

### 2.3 Greeting header card

A small `Card` or padded `Container` at the top of the scroll:

```
Good [morning/afternoon/evening], @joseph ☀️🌤️🌙
3 chats active  ·  5 projects
```

- Time-of-day greeting using `DateTime.now().hour` buckets:
  - 5–11 → "Good morning" ☀️
  - 12–17 → "Good afternoon" 🌤️
  - 18–4 → "Good evening" 🌙
- Username from `account.login` (already available in `HomeScreen`).
- Summary stat line: count of conversations with `status == running |
  awaitingInput` as "N chats active"; total repo count as "M projects".
- Styled as `colorScheme.primaryContainer` background, rounded corners.
  Compact — ~72dp tall. No tap target (it's decorative info).

### 2.4 Bottom navigation bar

Add a `BottomNavigationBar` (Material 3 `NavigationBar`) to `HomeScreen`:

| Tab | Icon | Label | Action |
|---|---|---|---|
| **Home** | `home_outlined` / `home` (selected) | Home | Current `HomeBody` |
| **Projects** | `folder_outlined` / `folder` | Projects | `ProjectListScreen` (pushed, stays on stack) |
| **Ralph** | `smart_toy_outlined` / `smart_toy` | Ralph | `RalphDashboardScreen` for the current project, or a project-picker sheet if no active loop |
| **Settings** | `settings_outlined` / `settings` | Settings | `SettingsHubScreen` |

Implementation: `HomeScreen` becomes a `StatefulWidget` (or `ConsumerStatefulWidget`)
holding a `_selectedTab` index. The body swaps between the tab contents.
Use `IndexedStack` so the Home body's scroll position is preserved when
the user visits Projects and comes back.

The bottom nav shows a **badge** on the Ralph tab when a loop is running
or has pending questions (same data as `RalphStatusTile` — share the
provider).

### 2.5 Collapsible "Recent chats" section

Replace the `Expanded(child: _RecentChatsPane(...))` fixed-height pane with
a collapsible section:

- Default: collapsed to show the **5 most-recent** chats.
- An expansion chevron in the section header (`▾`/`▸`) toggles to show all
  25. A "Show 20 more" button at the bottom of the 5-item view is an
  alternative affordance.
- State: persisted locally via `shared_preferences` key
  `home.recents_expanded` (bool). Defaults to `false` (collapsed).
- The section header shows "Recent chats (25)" with the count in parens
  when collapsed, so the user knows how many there are without expanding.
- When the search bar has a non-empty query, the section ignores the
  collapsed/expanded state and shows ALL matching results (§3).

### 2.6 Projects section

- Remove the hard `Expanded` constraint. Render as a `SliverList` or a
  regular `Column` inside the single scroll. Projects no longer fight
  "half the screen" with chats.
- Keep the "Browse all" → `ProjectListScreen` button in the section header.
- Show at most **8 projects** on the home page; a "Browse all N projects →"
  row at the bottom if there are more.

### 2.7 Ralph status strip

Re-use the existing `RalphStatusTile` widget directly. Place it between the
greeting card and the "Recent chats" section header. It already shows a
`SizedBox.shrink()` when no loop is running, so it's safe to include
unconditionally.

---

## 3. Smart search

### 3.1 Search bar UX

Tapping the 🔍 icon in the app bar OR the `SearchBar` widget (if added to the
body) shows an inline search text field that replaces the app bar title
area (standard Material `SearchAnchor` or `AppBar` `title` swap pattern).

As the user types:
1. **Local fuzzy filter runs immediately** (< 1ms) against the in-memory chat
   and project lists (§3.2).
2. If results exist → show them. No network call needed.
3. If zero local results AND the query is ≥ 3 chars → trigger **AI search
   fallback** after a 600ms debounce (§3.3).

Results are shown in a single unified list with section headers:
```
─── Chats ───────────────────────────────────────
  [matching chat rows]
─── Projects ───────────────────────────────────
  [matching project rows]
─── AI suggested ───────────────────────────────
  [AI-matched items, if fallback triggered]
```

### 3.2 Local fuzzy matching

**For chats** — fuzzy match against: `conv.title`, `conv.selectedRepository`.

**For projects** — fuzzy match against: `repo.fullName`, `repo.name` (the
part after the `/`), `repo.description`.

Fuzzy algorithm (no third-party dep needed — implement inline):

```dart
/// Returns a score 0.0–1.0 for how well [query] matches [target].
/// Uses a simple sliding-window token overlap:
///   - Normalise both to lowercase, split on [-_/ ] boundaries.
///   - Score = (matched tokens) / (max(queryTokens, targetTokens)).
/// "Busminder Driver" → tokens ["busminder","driver"]
/// "driver-busminder-flutter" → tokens ["driver","busminder","flutter"]
/// Matched tokens = 2, max = 3 → score = 0.667 → MATCH.
double fuzzyScore(String query, String target) { … }
```

Threshold: show a result if `score >= 0.4`. Sort by score descending.

This handles:
- "Busminder Driver" matching "driver-busminder-flutter" ✓
- "bug fix chat" matching a chat titled "Fixing the driver crash" — token
  overlap: "fix" ∩ "fixing" … use `startsWith` fallback when exact token
  fails. ✓
- Case differences ✓
- Delimiter differences (space vs dash vs underscore) ✓

### 3.3 AI search fallback (chat search only)

When local fuzzy search returns no chat matches AND the query is ≥ 3 chars,
call a new server endpoint:

```
GET /api/v1/conversations/ai-search?q=<urlencoded-query>
```

The server:
1. Fetches the user's recent conversation list (same as the normal list
   endpoint — scoped to the calling user's JWT, never cross-user).
2. Calls the user's default LLM profile with a **short summarisation
   prompt**:
   ```
   Given this list of chat titles and their last message excerpts,
   which conversation most likely matches the query "<query>"?
   Reply with ONLY the conversation ID of the best match, or "none"
   if nothing matches.

   Conversations:
   <id1>: <title1> | last message: <first 100 chars>
   <id2>: <title2> | last message: <first 100 chars>
   …
   ```
3. Returns `{ "conversation_id": "<id>", "confidence": 0.0–1.0 }` or
   `{ "conversation_id": null }` if the LLM says "none".

The Flutter client:
- Shows a "Searching with AI…" shimmer row while the call is in flight.
- On a confident result (`confidence >= 0.5`): shows the matched
  conversation in an "AI suggested" section with a sparkle icon ✨ and
  **automatically navigates** to it after a 1.2s delay (with a "Tap to
  cancel" toast so the user can abort the auto-navigate).
- On a low-confidence result (`0.3 ≤ confidence < 0.5`): shows it in the
  "AI suggested" section but does NOT auto-navigate — requires a tap.
- On `null` or `confidence < 0.3`: shows a red error snackbar:
  `"No chats or projects matched '$query'"`.

### 3.4 AI project search fallback

When local fuzzy search returns no project matches AND the query is ≥ 3
chars (after the chat AI search has already run or if the user has typed
something that looks project-specific — heuristic: no spaces, contains
`-` or `/`):

The client sends:
```
GET /api/v1/repositories/ai-search?q=<urlencoded-query>
```

Same shape as the chat endpoint but matches against `repo.fullName` and
`repo.description`. The server uses the same LLM-summarise-and-pick approach.
Auto-navigates to the project's `ProjectDetailScreen` on confident match.

### 3.5 No-results snackbar

After both local fuzzy AND AI fallback return nothing (or after AI call
errors), show:
```dart
ScaffoldMessenger.of(context).showSnackBar(
  SnackBar(
    content: Text('No results found for "$query"'),
    backgroundColor: colorScheme.error,
    behavior: SnackBarBehavior.floating,
  ),
);
```

### 3.6 Search scope toggle

A small row of filter chips below the search bar (appears only when the
bar is focused / has text):

```
  [✓ Chats]   [✓ Projects]
```

Users can deselect one to narrow to only chats or only projects. State is
in-memory only (not persisted — resets each time the search bar opens).

---

## 4. Server overlay patches

### 4.1 `GET /api/v1/conversations/ai-search`

New file:
`.pockethands-patches/v0/openhands/server/conversations/ai_search_route.py`

- Auth: JWT-required (standard middleware already applied).
- Query param: `q` (required, max 200 chars).
- Fetches the user's conversation list (max 50, sorted by `updated_at` desc).
  For each, grabs the conversation title and the FIRST user message (from
  `event_store` or the existing summary field — use whatever is cheapest;
  do NOT scan the full event log).
- Builds the LLM prompt (see §3.3). Calls the user's `default_llm_config`
  profile. Model call MUST have a hard 8s timeout — never block the client
  indefinitely.
- Returns `{ "conversation_id": str | null, "confidence": float }`.
- On any LLM error: returns `{ "conversation_id": null, "confidence": 0 }`.
  Never 500.

### 4.2 `GET /api/v1/repositories/ai-search`

Same pattern. Fetches the user's linked repositories (already available via
the existing `/api/v1/user/repositories` endpoint). Passes repo names +
descriptions to the LLM. Returns `{ "full_name": str | null, "confidence": float }`.

### 4.3 Mount both routes

Mount in `openhands/app_server/app.py` alongside the existing conversation
and repository routers. Do NOT mount in the deprecated `app.py` shim.

---

## 5. Dart-side new files / changed files

| File | Change |
|---|---|
| `lib/features/home/home_screen.dart` | Add `NavigationBar`, greeting card, search icon. Convert to `ConsumerStatefulWidget`. |
| `lib/features/home/home_body.dart` | Replace 50/50 split with collapsible sections. Extract `_fuzzyScore`. Add `_CollapsibleSection` widget. |
| `lib/features/home/home_search_bar.dart` | **NEW** — `HomeSearchBar` widget: typed-search state, local filter, debounce, AI fallback call, unified results list, filter chips. |
| `lib/services/home_search_service.dart` | **NEW** — `HomeSearchService`: `fuzzyFilterChats`, `fuzzyFilterRepos`, `aiSearchChats(query)`, `aiSearchRepos(query)`. Dio-backed. |
| `lib/features/home/home_search_service_provider.dart` | **NEW** — Riverpod provider for `HomeSearchService`. |

Existing files that must NOT be significantly refactored (only the minimum
changes for the integration):
- `lib/features/projects/project_list_screen.dart` — leave unchanged.
- `lib/features/conversations/chat_screen.dart` — leave unchanged.
- `lib/widgets/ralph_status_tile.dart` — reused as-is.

---

## 6. Visual design notes

- **Single scroll** feels much more native on mobile than the rigid 50/50
  split. The page reads top-to-bottom: greeting → status → recent work →
  projects.
- **Bottom nav** is the standard Android/iOS pattern. Developers expect it.
  The current top-bar icon cluster looks like a web app ported to mobile.
- **Collapsible chats** lets power users who have 25 chats see them all
  without wasting space for users who have 2.
- **Search bar** — the Material 3 `SearchAnchor`/`SearchBar` component is
  the right primitive. It slots into the AppBar via `actions` or as a
  standalone widget at the top of the body. Use whichever fits the existing
  `AppBar` structure better — both are acceptable.
- **Greeting card** — gives the screen a "start of session" feel. Keep it
  minimal: no animation, no padding abuse. `surfaceContainerHighest`
  background works in both light and dark theme.

---

## 7. Execution plan

1. **Bottom nav** first — it's structural and affects all tabs. Add
   `NavigationBar` to `HomeScreen`, move Projects icon out of app bar
   actions. Run `flutter test` — only the home app-bar tests change.
   Commit.

2. **Greeting header card** — pure additive widget above the chat section.
   No test changes. Commit.

3. **Collapsible sections** — replace the `Expanded` 50/50 split in
   `_HomeContent.build()` with the collapsible `_CollapsibleSection`
   widget. Update `home_screen_test.dart` if it asserts on the exact
   layout. Commit.

4. **Ralph status strip** — insert `RalphStatusTile` above the chats
   section (it's already self-hiding when no loop). No new wiring needed —
   pass a dummy `projectId: ''` and it returns `SizedBox.shrink()` when
   the server returns 404. Actually: use the `conversationId` of the
   most-recently-active chat as the `projectId` if available; otherwise
   omit the tile entirely (no blank space). Commit.

5. **Local fuzzy search** — add `home_search_service.dart` with `fuzzyScore`
   + `fuzzyFilterChats` + `fuzzyFilterRepos`. Add `HomeSearchBar` widget
   with local-only filtering first. Widget tests for the fuzzy score
   function. Commit.

6. **Search bar integration** — wire `HomeSearchBar` into the home screen.
   When query clears, show the normal home content; when query is non-empty,
   show the search results list. Commit.

7. **AI search endpoints (server overlay)** — `ai_search_route.py` (both
   conversations + repositories). Mount in `app_server/app.py`. Commit.

8. **AI search Flutter client** — add `aiSearchChats` + `aiSearchRepos` to
   `HomeSearchService`. Wire into `HomeSearchBar` with the debounce +
   auto-navigate logic (§3.3). Commit.

9. **No-results snackbar** (§3.5) + filter chips (§3.6). Commit.

10. **`flutter analyze` + `flutter test` green**. Write completion doc (§9).

---

## 8. Acceptance criteria

- [ ] Home screen has a `NavigationBar` with Home / Projects / Ralph /
      Settings tabs. Projects IconButton is gone from the app bar.
- [ ] Greeting card shows time-of-day greeting + active chat count + project
      count. Updates on each page visit.
- [ ] `RalphStatusTile` appears between greeting and chats when a loop is
      running; absent (zero height) otherwise.
- [ ] Recent chats section shows 5 items by default; "Show N more" expands
      to all. Collapsed/expanded state persists across app restarts.
- [ ] Projects section is a full scrollable list (not height-constrained to
      50%); shows 8 items with a "Browse all" button if more exist.
- [ ] Typing in the search bar filters chats AND projects locally (fuzzy).
  - "busminder driver" returns a project named "driver-busminder-flutter".
  - "bug" returns chats with "bug" in the title.
- [ ] AI search triggers after 600ms debounce when local results are 0.
- [ ] On confident AI match: auto-navigates after 1.2s with a cancel toast.
- [ ] On no match (local + AI both fail): red snackbar with the query text.
- [ ] Filter chips allow narrowing search to chats-only or projects-only.
- [ ] `flutter analyze` clean; `flutter test` green.
- [ ] No regression in the existing navigation (ChatScreen, ProjectDetail,
      Settings, onboarding).

---

## 9. Required completion doc

Write `docs/GOCODE_HOME_UX_OVERHAUL_SUMMARY.md` with:
what changed per step, file list, test count, acceptance status, any
deferred items.

---

## 10. One-line summary for the queue

> Replace the rigid 50/50 home-screen split with a scrollable single-column
> layout (greeting card, Ralph strip, collapsible chats, projects list) +
> a bottom nav bar + a smart search bar with local fuzzy matching and an
> AI-fallback that auto-navigates to the best-matching chat or project.
