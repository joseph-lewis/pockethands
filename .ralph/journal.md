# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-06-02 18:55
- Task picked: Home screen has a `NavigationBar` with Home / Projects / Ralph / Settings tabs. Projects IconButton is gone from the app bar.
- Result: success
- Tests: pass (flutter test test/home_screen_test.dart — 14/14)
- Lint: pass (flutter analyze on touched files — no issues)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 10/10 modules failed — infra outage; skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/home/home_screen.dart, pockethands/test/home_screen_test.dart
- Commit: (see below)
- Notes: NavigationBar with 4 tabs; Home=persistent body, Projects/Ralph/Settings=pushed routes (selectedIndex stays 0). Ralph tab → ActiveRunsScreen (no per-project context on home yet; richer picker is a later PRD step). Left .ralph/ driver runtime state (loop.lock/queue.json/state.json) untouched; scoped commit to task files only.

### iter-002 @ 2026-06-02 18:55
- Task picked: Greeting card shows time-of-day greeting + active chat count + project count. Updates on each page visit.
- Result: success
- Tests: pass (flutter test test/home_screen_test.dart --timeout=60s — 18/18, +4 new)
- Lint: pass (flutter analyze on 4 touched files — No issues found)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 10/10 modules failed — infra outage; skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/home/home_greeting_card.dart (new), pockethands/lib/features/home/home_screen.dart, pockethands/lib/features/home/home_body.dart, pockethands/test/home_screen_test.dart
- Commit: (see below)
- Notes: New HomeGreetingCard (primaryContainer, ~72dp, decorative). Top-level pure helpers greetingForHour/greetingEmojiForHour (buckets 5-11/12-17/18-4) + activeChatCount (running+awaitingInput). Counts reuse HomeBody's value-equal chat/repo queries → shared Riverpod cache, no double fetch (promoted _linkedProviderKinds → public homeLinkedProviderKinds). DateTime.now().hour recomputed each build ⇒ updates on each page visit. Stayed narrowly scoped (no layout overhaul — later tracker tasks). Left .ralph/ driver runtime state untouched; scoped commit to task files.

### iter-003 @ 2026-06-02 19:00
- Task picked: `RalphStatusTile` appears between greeting and chats when a loop is running; absent (zero height) otherwise.
- Result: success
- Tests: pass (flutter test test/home_screen_test.dart --timeout=60s — 25/25, +7 new; ralph_status_tile_test 9/9 unaffected)
- Lint: pass (flutter analyze on 3 touched files — No issues found)
- Sentinel: unreachable (reviewer provider cx/gpt-5.5-review 401 token_invalidated, 8/8 modules failed — same infra outage; skip_if_unreachable=true → gate passed; runId fn246s32466wmzrxqqvp1dxz)
- Files changed: pockethands/lib/features/home/home_body.dart, pockethands/lib/features/home/home_screen.dart, pockethands/test/home_screen_test.dart
- Commit: (see below)
- Notes: New HomeRalphStrip (ConsumerWidget) + pure mostRecentChatProjectId helper in home_body.dart; inserted const HomeRalphStrip() into HomeScreen body Column between HomeGreetingCard and Expanded(HomeBody) (§2.7). Reuses the SAME value-equal chats query HomeBody/greeting card watch → shared cache, no extra fetch. projectId = most-recently-updated chat id; null (no chats) ⇒ strip = SizedBox.shrink, so no blank space (§7 step 4). Existing RalphStatusTile already self-collapses on 404/idle ⇒ strip only takes height while a loop runs. onTap pushes RalphDashboardScreen for that projectId. Test gotcha: tile mounts LATE (after chats future) so its first poll's Dio response leaves a zero-duration FakeTimer at the pumpAndSettle boundary — a second pumpAndSettle flushes it (unmounting instead would schedule an autoDispose Timer(0) — worse). Left .ralph/ driver runtime state untouched; scoped commit to task files.
