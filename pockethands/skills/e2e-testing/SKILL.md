---
name: e2e-testing
description: >-
  Run end-to-end / QA test sweeps for the Pockethands Flutter app. Use when the
  user asks for E2E testing, a QA pass, a regression sweep, or to verify a
  feature works on a real device. Covers the `/ralph` flow — slash commands,
  SSE streams, and queue management — in a dedicated section.
---
# Pockethands E2E Testing

This skill drives end-to-end test sweeps for the Pockethands Flutter client. A
sweep combines three layers:

1. **Widget tests** (`flutter test`) — fast, hermetic, run on every sweep. They
   are the *synthetic E2E* layer: real widgets, scripted fake servers, no device.
2. **Native device tests** (Marionette MCP) — drive a real Flutter build on a
   connected device/emulator. Use when the user asks to verify on a phone.
3. **Web tests** (Playwright MCP) — only for the web build / any web surface.

Save every sweep report to `docs/test-reports/` in the project (date-stamped,
e.g. `docs/test-reports/e2e-2026-05-22.md`).

## Running a full sweep

```bash
cd pockethands
flutter analyze            # static gate — must be clean
flutter test               # whole widget-test suite
```

For a focused sweep, pass the test files explicitly:

```bash
flutter test test/ralph_api_test.dart test/ralph_dashboard_screen_test.dart \
              test/ralph_progress_screen_test.dart test/ralph_stream_screen_test.dart \
              test/ralph_queue_screen_test.dart test/ralph_archives_screen_test.dart \
              test/ralph_status_tile_test.dart test/ralph_queue_attach_widget_test.dart \
              test/slash_command_handler_test.dart
```

A sweep is GREEN only when `flutter analyze` reports no issues **and** every
test file passes.

---

## The `/ralph` flow

The `/ralph` feature lets a phone user start and watch an autonomous build loop
running on the server. It has three testable surfaces — **slash commands**,
**SSE streams**, and **queue management**. Every Pockethands E2E sweep MUST
exercise all three.

### 1. Slash commands

`/ralph*` commands are parsed by `lib/services/slash_command_handler.dart` (a
stateless regex parser) and wired into `chat_input.dart`. The recognised tokens
(plus aliases) are:

| Command | Kind | Notes |
|---|---|---|
| `/ralph <text>` + PRD attachment | start | needs a PRD file attached |
| `/ralph-status` | status | cheap "is it still going?" |
| `/ralph-progress` | progress | rich morning-after report |
| `/ralph-stream`, `/ralph-tail`, `/ralph-watch`, `/ralph-live` | stream | live SSE pane |
| `/ralph-stop` | stop | confirm, then graceful stop |
| `/ralph-answer <id> <answer>` | answer | answers a paused question |
| `/ralph-queue`, `/ralph-queue-list` | queueList | list pending PRDs |
| `/ralph-queue-add` | queueAdd | needs a PRD file attached |
| `/ralph-queue-remove <pos>` | queueRemove | |
| `/ralph-queue-clear` | queueClear | confirm modal |
| `/ralph-review` | review | archives list |

**How to test (synthetic E2E):** fire each command through the parser via
simulated text input and assert the handler dispatches to the correct
`RalphApi` call. The longest-first token table means `/ralph-queue-add` must
never collapse onto `/ralph-queue`; non-`/ralph*` text must fall through
untouched so the composer sends it as a normal message. Coverage lives in
`test/slash_command_handler_test.dart`. A command that needs an
attachment (`/ralph`, `/ralph-queue-add`) without one must surface the
"attach a PRD" prompt, not silently fail.

**On-device check:** type each command in a real conversation and confirm the
agent invokes the matching MCP tool (see `.openhands/microagents/ralph-*.md`).

### 2. SSE streams

`/ralph-stream` opens a Server-Sent-Events connection to
`GET /ralph/stream?duration_sec=1800&interval_sec=3&lines=120` and renders the
live tmux pane in `lib/screens/ralph_stream_screen.dart`.

**How to test (synthetic E2E):** drive `RalphStreamScreen` with a controlled
`StreamController` (the `streamOpener` test seam) and assert every event
variant renders correctly:

- `header` / `lines` / `footer` — append-only log growth.
- `rollover` — clears the log; a `queue_advance` rollover adds a banner.
- `heartbeat` — idle keep-alive strip, no log growth.
- `extension` — `granted` shows a 📈 banner; `denied` shows a 💀 banner.
- `end` — final banner, Stop action hidden.

**Critical UX rule (PRD §7.5):** the screen must NOT show "stuck"/hang UI just
because an iter has run a long time — iters can legitimately run up to 90 min.
Hang-like UI fires ONLY on a `denied` extension, an explicit `RALPH_HANG`
exit marker in `footer`, or a `paused_thrash`/`blocked`/`awaiting_human` status.
Assert this explicitly: a long-running-but-productive iter stays neutral.

**Lifecycle:** closing the stream screen, backgrounding the app, or tapping
Stop must cancel the subscription so the server reaps the `ralph_stream.sh`
subprocess (~1s). Test backgrounding via a `WidgetsBindingObserver` lifecycle
event and assert the stream subscription is cancelled.

**On-device check:** open `/ralph-stream`, confirm the log grows every ~3s, then
background the app and verify the SSE socket closes (`ps aux | grep
ralph_stream` on the server shows no orphan).

### 3. Queue management

`lib/screens/ralph_queue_screen.dart` manages the per-project PRD queue via
`GET /ralph/queue` and the `POST /ralph/queue/{add,remove,clear}` endpoints.

**How to test (synthetic E2E):** render the screen against a scripted fake Dio
adapter and cover every state + action:

- **States:** empty queue, `queue_halted=true` (yellow banner + reason),
  running loop + non-empty queue ("Next up after current loop: <title>" strip).
- **Add:** pick a PRD file → `POST /ralph/queue/add` with base64 markdown; a
  PRD with no tracker checkboxes returns a `no_tracker_checkboxes` 422 and the
  screen must show friendly copy.
- **Remove:** swipe-left a row → confirm → `POST /ralph/queue/remove`; the row
  stays put if the server call fails; positions re-number after success.
- **Clear:** "Clear all" → confirm modal → `POST /ralph/queue/clear`; the
  button is disabled when the queue is empty.

**Isolation invariant:** queue operations in one project's conversation must
never touch another project's queue. When testing two concurrent loops, assert
`queue.json` mtimes + contents stay independent.

Coverage lives in `test/ralph_queue_screen_test.dart` and
`test/ralph_queue_attach_widget_test.dart` (the shared PRD picker).

---

## Sweep checklist

A Pockethands E2E sweep is complete only when:

- [ ] `flutter analyze` is clean.
- [ ] The full `flutter test` suite passes.
- [ ] The `/ralph` slash-command parser test passes (all 12 commands + aliases).
- [ ] The SSE stream test passes (every event variant + no false "stuck" UI).
- [ ] The queue-management tests pass (all states + add/remove/clear actions).
- [ ] A date-stamped report is written to `docs/test-reports/`.
