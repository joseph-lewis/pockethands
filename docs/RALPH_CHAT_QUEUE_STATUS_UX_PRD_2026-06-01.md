---
tags: [project-doc, openhandapp, gocode, ralph, queue, ux, flutter, prd]
date: 2026-06-01
status: planned
---

# GoCode — Ralph Chat-Page Theming + Queue Status Banner (PRD)

**Codename:** `RALPH_CHAT_QUEUE_UX`
**Author:** Claude for Joseph
**Date:** 2026-06-01
**Target loop:** Ralph (queueable)
**Status:** Ready to queue

---

## 0. TL;DR for the runner

Four tightly-related UX improvements, all Flutter-side unless otherwise marked:

1. **Chat-page Ralph-mode persistence fix** — when the app is killed and
   relaunched, the chat re-opens in the correct mode (orange if Ralph mode was
   active). The persistence layer already exists; this task audits and fixes
   the boot sequence so the themed chrome appears on the FIRST frame, not
   after a flicker.

2. **Chat-page collapsible Ralph/queue status banner** — an unobtrusive
   pill/FAB anchored above the composer, visible whenever a Ralph loop is
   active for the current project. Collapsed: shows status icon + % complete.
   Expanded (tapped): full status card with ETA, elapsed time, queue count,
   and — if queue non-empty — a mini queue sheet. Refreshes silently every
   2 minutes and on every page open.

3. **Queue panel: drag-to-reorder + ETA** — the existing `RalphQueueScreen`
   gains (a) drag-to-reorder for pending entries via a new
   `POST /ralph/queue/reorder` server endpoint, (b) per-entry ETA-until-start
   estimates, and (c) a friendly description excerpt. The running/active PRD
   row is NOT draggable (locked at the top).

4. **Queue panel: confirm-before-delete dialog** — the existing swipe-to-
   remove goes through a `showDialog` confirmation step before calling the
   server. Also adds a discrete "✕ Remove" icon button on each row as an
   alternative to swipe for users who find swipe ambiguous.

**Scope:** Flutter client + one new server overlay endpoint for reorder.
**NOT in scope:** changes to ralph loop orchestration, AGENTS.md rules, backend
Python beyond the single overlay patch, the `ralph_progress_screen.dart` report
view, or the warm-sandbox fast-start work (separate PRD).

---

## 1. Context and ground truth

### 1.1 Existing infrastructure the runner MUST reuse (do not rebuild)

| Asset | Path | Reuse for |
|---|---|---|
| `ComposerMode` enum + persistence | `pockethands/lib/features/conversations/composer_mode.dart` | Ralph-mode persistence (already works; audit the bootstrap race in §2) |
| `ComposerModeController` + `composerModeControllerProvider` | same file | Read `state` to decide whether to show the orange theme |
| `ComposerModeToggle` widget | `lib/features/conversations/composer_mode_toggle.dart` | The toggle that already sets/persists the mode |
| `RalphStatusTile` | `lib/widgets/ralph_status_tile.dart` | Existing compact tile — the banner in §3 is NOT a replacement; it co-exists (tile is on the project home screen, banner is on the chat screen) |
| `RalphDashboardScreen` | `lib/screens/ralph_dashboard_screen.dart` | The "expand → view full dashboard" target |
| `RalphQueueScreen` | `lib/screens/ralph_queue_screen.dart` | Extended in §4 (drag-reorder + confirm-delete + ETA) |
| `RalphApi` + `RalphStatus` / `RalphQueue` / `RalphQueueEntry` models | `lib/services/ralph_api.dart` | Add `queueReorder` method (§4.3); consume existing models |
| Existing orange accent in `ralph_progress_screen.dart` | line 575: `Colors.orange.shade800` | Use the same colour token for the chat-page Ralph chrome |
| Server queue endpoints (list/add/remove/clear) | `.pockethands-patches/v0/openhands/server/ralph/queue_routes.py` | Add `POST /ralph/queue/reorder` alongside them (§4.3) |

### 1.2 What the warm-sandbox PRD §12 already specifies (do NOT redo)

`POCKETHANDS_WARM_SANDBOX_FAST_CHAT_START_PRD_2026-06-01.md` §12 already
specifies a full chat-page Ralph theming pass (app bar colour, status strip,
empty-state placeholder). **IF that PRD has already landed** (check git log),
skip the visual chrome in §2.2 below and do only the persistence boot-sequence
fix (§2.1). If it has NOT landed, implement §12 of that PRD as part of this
task — the spec there is authoritative, this PRD adds nothing new to the
visual theme beyond what §12 says.

The runner MUST check `git log --oneline | head -40` for a commit matching
`warm.*sandbox.*ralph.*mode` or `ralph.*theming` before starting §2.

---

## 2. Task A — Ralph-mode persistence: survive app kill + relaunch

### 2.1 The problem

`ComposerModeController._bootstrap()` is async fire-and-forget. On a cold
start the widget tree renders first with the default `ComposerMode.agent`
state, then the `_bootstrap` future resolves and flips to `ralph` if the
user had that saved. This produces a one-frame flicker: the chat opens in
agent colours, then snaps to orange. On slower devices this can be visible
for 100–300ms.

Additionally if `composerModeControllerProvider` is `autoDispose`, the
provider tears down when the chat screen is popped. When the user re-opens
the same chat the controller is recreated fresh — the persisted mode IS
loaded correctly (that's what `_bootstrap` does), but there is a brief
window where the agent chrome appears.

### 2.2 Fix spec

**F-A1 — Pre-warm the mode before the route transition.**

In the function or widget that **navigates to** `ChatScreen`, read the
persisted mode via `ComposerMode.fromStorageValue(prefs.getString(key))`
BEFORE pushing the route. Pass the pre-read mode as a constructor parameter
`initialMode` to `ChatScreen`. The chat screen feeds this as the
`override` initial value of `composerModeControllerProvider` so the first
`build()` call already has the correct mode — `_bootstrap` then confirms it
with no visible flip.

Pseudocode:
```dart
// In the navigation call-site (wherever go_router / Navigator pushes ChatScreen):
final prewarmedMode = await ref
    .read(composerModeStoreProvider)
    .load(composerModeKeyForConversation(conversationId));
context.goNamed(
  ChatScreen.routeName,
  pathParameters: {'conversationId': conversationId},
  extra: ChatScreenExtra(initialComposerMode: prewarmedMode),
);
```

`ChatScreen` then uses `ProviderScope.overrides` or passes the value to
`ComposerModeController`'s constructor (whichever is less disruptive to
existing tests).

**F-A2 — Smoke test.**

Add one widget test: start app cold with `InMemoryComposerModeStore` seeded
with `ralph` for `conversationId='c1'`. Navigate to `ChatScreen('c1')`.
Assert that on the FIRST frame (before any timers fire) the chat app bar
has the Ralph orange accent, NOT the default accent.

> If the warm-sandbox PRD §12 ralph theming is not yet landed, this test
> will need a stub for the orange chrome. The test MAY be written against
> the pre-§12 visual contract if §12 is pending — just ensure the
> `ComposerMode.ralph` state is pre-populated on frame 0.

---

## 3. Task B — Collapsible Ralph/queue status banner on the chat page

### 3.1 Overview

A floating status indicator lives on the chat screen whenever a Ralph loop is
active for the current conversation's project. It is:

- **Unobtrusive by default:** a small pill/chip anchored above the composer
  toolbar. Shows: a coloured status dot + "Ralph NN%" (completion percentage)
  + "+N queued" if applicable. Does NOT overlap the message list.
- **Expanded on tap:** slides up (or shows a modal bottom sheet) with the
  full status card (§3.3). The expanded view is dismissible.
- **Auto-hidden:** collapses to nothing when there is no active Ralph loop
  for this project (status 404 or `status ∈ {idle, none, no_loop}`).
- **Loading state:** while the first poll is in flight, shows a subtle
  shimmer/skeleton version of the pill so the section is visible but clearly
  loading. NEVER shows a blank gap.

### 3.2 Placement and z-order

The banner is a `Stack` overlay at the bottom of the chat page's `Scaffold`
body, sitting between the message list and the composer. It MUST NOT:
- Overlap the send button
- Push the message list upward (use `Stack`, not `Column` insertion)
- Obstruct the keyboard

Implementation: wrap the existing composer widget tree in a `Stack` and
overlay the pill as a `Positioned(bottom: composerHeight + 8, ...)`. The
pill has a fixed height of ~32dp.

### 3.3 Collapsed pill spec

```
[ ● ] Ralph 64%   +2 queued  ›
```

| Element | Detail |
|---|---|
| Status dot | Same `_statusChrome` color as `ralph_status_tile.dart` (reuse that helper) |
| "Ralph NN%" | `${(trackerDone/trackerTotal*100).round()}%` — "Ralph —%" when trackerTotal==0 |
| "+N queued" | Only shown when `queuePendingCount > 0`. Same style as `_QueuedBadge` in `ralph_status_tile.dart` |
| `›` chevron | Indicates tappable. Rotates 90° when expanded |
| Background | `colorScheme.surfaceContainerHighest.withOpacity(0.95)`, elevation 2, rounded pill (radius 16) |
| Tap target | Entire pill. Opens the expanded card (§3.4) |

### 3.4 Expanded card spec

Tapping the pill opens a `showModalBottomSheet` with `isDismissible: true`,
`showDragHandle: true`. The sheet shows:

**Section 1 — Current run**

| Field | Source |
|---|---|
| Status badge | `_statusChrome(s.status).verb` + coloured icon |
| Branch / loop id | `s.loopId` |
| Progress | "NN / MM tasks ✓" linear bar (same as dashboard) |
| % complete | Integer percent, large text |
| ETA to finish | `_etaToFinish(s)` — see §3.5 |
| Total elapsed | `_fmtDuration(s.runtimeSeconds)` |
| Last commit | Truncated to 1 line |

**Section 2 — Queue** (only shown when `queuePendingCount > 0`)

A compact list of pending queue entries from the most recent `GET /ralph/queue`
call (cached; not re-fetched just to open the sheet). Each row:

```
  [position]  <PRD title>         ETA to start: ~Xh Ym
```

Tapping a row does nothing (read-only in the sheet). A "Manage queue →"
button at the bottom opens the full `RalphQueueScreen`.

**Section 3 — Actions**

Two buttons at the bottom:
- "Open dashboard →" — navigates to `RalphDashboardScreen`
- "Stop loop" — shows the same confirmation dialog as the dashboard's stop
  button, then calls `POST /ralph/stop`

### 3.5 ETA calculation (`_etaToFinish`)

```dart
String _etaToFinish(RalphStatus s) {
  if (s.trackerTotal <= 0 || s.runtimeSeconds <= 0) return '—';
  final done = s.trackerDone;
  final total = s.trackerTotal;
  if (done <= 0) return '—';
  final secPerTask = s.runtimeSeconds / done;
  final remaining = (total - done) * secPerTask;
  if (remaining <= 0) return 'almost done';
  return '~${_fmtDuration(remaining.round())}';
}
```

The same formula applies to "ETA until start" for queue entries: multiply
the estimated time-to-finish the current PRD by the queue position's offset.

For queue entry at position `i` (0-indexed after the running PRD):
```
etaToStart(i) = etaToFinish(current) + sum(avgSecondsPerPrd * i)
```
Where `avgSecondsPerPrd = s.runtimeSeconds / (done / total)` (inverse of
the per-task rate scaled to full PRD). When no history exists, fall back
to a flat "~1h per PRD" constant.

### 3.6 Polling

- Poll `GET /ralph/status` (cheap — same endpoint `RalphStatusTile` uses)
  every **2 minutes** when the chat screen is mounted.
- ALSO trigger a fresh poll every time the chat screen comes to the
  foreground (use `WidgetsBindingObserver.didChangeAppLifecycleState` or
  the route's `RouteAware.didPopNext`).
- The expanded modal bottom sheet shows the data already in memory; it does
  NOT trigger its own poll. The pill's cached data is "good enough" for the
  sheet — adding a spinner just for the sheet open is anti-UX.
- When a poll succeeds, cache the result in the widget's state. When it
  fails (network, no loop), keep the last successful value silently —
  only clear it after 3 consecutive failures (then hide the pill entirely).

### 3.7 Provider name

`chatRalphStatusProvider(conversationId)` — `AutoDisposeFutureProvider.family`
feeding `RalphStatus?`. The poll timer lives in the `ConsumerStatefulWidget`
layer, not in the provider itself (same pattern as `RalphStatusTile`).

### 3.8 Key widget tests

- Pill is absent when `GET /ralph/status` returns 404 (no loop).
- Pill shows "Ralph 65%" when `trackerDone=13, trackerTotal=20`.
- Pill shows "+2 queued" when `queuePendingCount=2`.
- Tapping pill opens the bottom sheet with the ETA row visible.
- Sheet shows "Manage queue →" button when queue non-empty.
- Sheet "Stop loop" button shows confirmation dialog; confirming calls
  `POST /ralph/stop`.
- Pill is in loading/shimmer state while the first poll is in flight.

---

## 4. Task C — Queue screen: drag-to-reorder + ETA + confirm-delete

### 4.1 Overview

Extend `RalphQueueScreen` (do NOT replace it). Three additions:

1. Drag-to-reorder via `ReorderableListView` (replaces the existing
   `ListView` for the pending entries list only).
2. ETA-until-start per entry.
3. Confirm-before-delete dialog (replaces silent swipe-to-remove).

### 4.2 ReorderableListView spec

**The running/active PRD row is pinned at the top and NOT draggable.**

The server's `GET /ralph/queue` returns entries tagged with
`status: "active" | "pending"`. The active entry (if any) is rendered
first as a non-draggable `Card` with a lock icon. Pending entries below it
are rendered inside `ReorderableListView`.

```dart
ReorderableListView(
  onReorder: (oldIndex, newIndex) => _handleReorder(oldIndex, newIndex),
  children: [
    for (final entry in _pendingEntries)
      _QueueRow(key: ValueKey(entry.id), entry: entry),
  ],
)
```

`_handleReorder` calls `_reorderOptimistic(oldIndex, newIndex)` (updates
local `_entries` immediately for snappy UX) then fires
`api.queueReorder(...)` to persist server-side. If the server call fails,
roll back to the pre-reorder order and show a snackbar.

The drag handle is a standard `ReorderableDragStartListener` wrapping a
`Icons.drag_handle` icon on the LEFT of each row (standard Material pattern).

### 4.3 New server endpoint: `POST /ralph/queue/reorder`

Add a new overlay patch file:
`.pockethands-patches/v0/openhands/server/ralph/queue_reorder_route.py`

Or — preferably — extend the existing queue routes file
(`.pockethands-patches/v0/openhands/server/ralph/queue_routes.py`) with
one new route:

```
POST /api/v1/ralph/queue/reorder
Body: { "project_id": "...", "ordered_ids": ["id1", "id2", ...] }
Response 200: { "queue": <same shape as GET /queue response> }
Response 400: if any id is the active entry (cannot reorder active PRD)
Response 404: if project has no queue
```

Server logic:
1. Load `queue.json` for the project.
2. Reject if any `id` in `ordered_ids` belongs to an `active` entry.
3. Rewrite the `entries` array to match the new order (active entry stays
   first/unchanged; pending entries are reordered per the client's list).
4. Atomically write `queue.json` back (same safe-write pattern as the
   existing queue endpoints).
5. Return the updated queue.

**Dart client method** — add to `RalphApi`:
```dart
Future<RalphQueue> queueReorder({
  required String baseUrl,
  required String projectId,
  required List<String> orderedIds,
})
```

### 4.4 ETA-until-start per queue row

Each pending queue row shows a subtitle:
```
ETA to start: ~2h 14m    (or "—" when not enough data)
```

Use the same `_etaToFinish` formula from §3.5 to estimate how long the
current PRD has left, then add `(position - 1) × avgSecondsPerPrd` for
entries behind the next one. `avgSecondsPerPrd` is derived from the current
run's `runtimeSeconds / (trackerDone / trackerTotal)`.

This requires the queue screen to also have `_status: RalphStatus?` (which
it already fetches for the `queue_halted` flag — no extra network call).

### 4.5 Confirm-before-delete

Replace the existing `Dismissible`-only swipe-to-remove with:

1. Keep swipe-left (Dismissible) but override `confirmDismiss` to show a
   `showDialog` confirmation:

```
Delete from queue?

"<PRD title>" will be removed from the queue. This cannot be undone.

[ Cancel ]  [ Remove ]
```

The `Remove` button is styled with `TextButton(style: danger color)`.
Only calls `api.queueRemove` after user confirms.

2. Add a `IconButton(icon: Icon(Icons.remove_circle_outline))` on the
   trailing of each pending row as an alternative delete path. Tapping it
   shows the same confirmation dialog.

3. The existing "Clear all" bottom action ALREADY has a confirm modal (per
   the current code) — leave it unchanged.

### 4.6 PRD description excerpt on each row

Each queue row subtitle shows a 1-line excerpt of the PRD description when
`RalphQueueEntry.description` is non-empty (the server already returns this
field in the queue list response — check `ralph_api.dart`'s `RalphQueueEntry`
model for the field name). If the field is missing/empty, show only the ETA.

### 4.7 Auto-refresh

The queue screen currently only refreshes on mount and after user actions.
Add a 2-minute periodic timer (same cadence as the chat banner, §3.6) that
silently re-polls `GET /ralph/queue` + `GET /ralph/status`. Display a subtle
"Last updated Xs ago" line at the bottom (greyed out, small font). The
screen ALSO re-polls every time the app comes to foreground.

### 4.8 Key widget tests for Task C

- `ReorderableListView` drag: `onReorder(0, 2)` calls `queueReorder` with
  the right id order and updates the list optimistically.
- Dragging the active entry is NOT possible (the active row uses a
  non-draggable key / is outside the `ReorderableListView`).
- Server reorder failure rolls back the list and shows a snackbar.
- Swipe-to-remove shows confirmation dialog; cancelling leaves the row;
  confirming removes it.
- Remove icon button (trailing) also shows the same confirmation dialog.
- ETA subtitle appears when `_status.trackerTotal > 0`.

---

## 5. Task D — Wire the queue panel into the chat screen's route

The expanded modal bottom sheet (§3.4) has a "Manage queue →" button. Wire
it to navigate to `RalphQueueScreen` passing the conversation's `projectId`.

The `RalphQueueScreen.routeName` and `RalphQueueScreen.routePath` are
already defined. Use `context.goNamed(RalphQueueScreen.routeName, ...)`.

No new routes needed — just ensure `RalphQueueScreen` is already in the
go_router config (check `app.dart`; add it there if missing).

---

## 6. Execution plan (suggested order)

1. **Check warm-sandbox PRD §12** — did it land? (`git log --oneline | head -40`).
   - If YES: §2 only needs the persistence boot fix (F-A1 + F-A2).
   - If NO: implement §12 of the warm-sandbox PRD THEN F-A1 + F-A2.

2. **Task A** — persistence pre-warm + smoke test (§2). Commit.

3. **Task C, server patch** — add `POST /ralph/queue/reorder` to the overlay
   (§4.3). Write the patch file. Commit.

4. **Task C, Dart client** — add `RalphApi.queueReorder` + `RalphQueueEntry`
   model updates (§4.3). Tests. Commit.

5. **Task C, queue screen** — `ReorderableListView`, confirm-delete, ETA, auto-
   refresh (§4.2–§4.7). Tests (§4.8). Commit.

6. **Task B** — chat-page status pill + expanded sheet (§3). Tests (§3.8). Commit.

7. **Task D** — route wiring for "Manage queue →" (§5). Confirm navigation works
   in the test harness. Commit.

8. **Final verification** (§8).

---

## 7. Hard constraints (do NOT violate)

1. **Never edit backend Python on the Mac.** All server changes are overlay
   patches under `.pockethands-patches/v0/…` (AGENTS.md rule 1).
2. **Never commit secrets.** No service-account JSON, env files, keys (AGENTS.md rule 2).
3. **Per-user isolation** — the reorder endpoint MUST be JWT-authenticated and
   only reorders the requesting user's queue. Copy the auth guard from the
   existing queue routes.
4. **The active PRD is never reorderable, never deletable via reorder.** The
   server MUST reject `ordered_ids` that include the active entry id;
   the Flutter client MUST NOT render a drag handle for it.
5. **The status pill must not block the keyboard or the composer send button.**
6. **Commit before walking away** — Ralph auto-commits each iter (AGENTS.md rule 5).

---

## 8. Acceptance criteria

- [ ] Cold-launch chat that was in Ralph mode → orange chrome visible on the
      FIRST frame, no flicker.
- [ ] Kill app while in ralph-mode chat → relaunch → same chat → still orange.
- [ ] Chat-page pill appears when `GET /ralph/status` returns a running/paused
      loop for this project's `projectId`.
- [ ] Pill shows correct `%` and `+N queued` badge.
- [ ] Tapping pill opens expanded sheet with ETA, elapsed time, queue list.
- [ ] Sheet "Manage queue →" navigates to `RalphQueueScreen`.
- [ ] Sheet "Stop loop" shows confirm dialog; confirming stops the loop.
- [ ] Pill is absent / shimmer when no loop / first poll in flight.
- [ ] Pill refreshes every 2 min (testable via `TestWidgetsFlutterBinding`
      fake timers) and on app-resume.
- [ ] Queue screen: pending entries are drag-reorderable.
- [ ] Queue screen: active entry is NOT draggable (no drag handle, pinned top).
- [ ] Queue screen: dragging calls `POST /ralph/queue/reorder`; server reject
      rolls back with snackbar.
- [ ] Queue screen: swipe OR ✕ icon both show confirm dialog before delete.
- [ ] Queue screen: each row shows ETA-until-start when status data available.
- [ ] `flutter analyze` clean; `flutter test` green.

---

## 9. Required completion doc

Write `docs/RALPH_CHAT_QUEUE_UX_SUMMARY.md` with: what changed per task,
file list, test count, acceptance criteria status.

---

## 10. One-line summary for the queue

> Add Ralph-mode persistence on first frame, a collapsible chat-page status
> pill with ETA + queue count, drag-to-reorder with confirm-delete in the
> queue screen, and per-entry ETA-until-start — all auto-refreshing every 2
> minutes, all read from the existing Ralph REST API with no new server
> dependencies beyond a single `POST /ralph/queue/reorder` overlay endpoint.
