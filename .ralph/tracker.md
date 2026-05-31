# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Add a `ComposerMode { agent, ralph }` enum + per-conversation state (Riverpod provider keyed by conversation id), persisted via the `composer_draft_store.dart` pattern (new key `mode:<conversationId>`, default `agent`).
- [x] Add an `Agent ⇄ Ralph` segmented toggle to the composer in `chat_screen.dart`, left of the model badge, with tooltip + a11y labels and stable `ValueKey('composer-mode-toggle')`.
- [x] Allow switching mode **mid-conversation**; the next `_send()` reads the current mode.
- [ ] Add GoRoutes in `app.dart` for the 5 Ralph screens (`/ralph/dashboard`, `/ralph/stream`, `/ralph/progress`, `/ralph/queue`, `/ralph/archives`), each taking a `projectId` (= conversation id) param.
- [ ] Replace the SnackBar-only `_handleSlashCommand` `StreamOpened` branch so it pushes `RalphStreamScreen` (real navigation).
- [ ] Mount a compact inline **Ralph status strip** (reuse `RalphStatusTile`) in the composer area, shown only when a loop is running for this conversation; include View-PRD / Stream / Stop affordances.
- [ ] Add an entry point to the Ralph dashboard from the chat app-bar overflow menu and from `home_body.dart`.
- [ ] Tests: widget test for the toggle (default agent, switch persists), route tests for the 5 screens, a test that `StreamOpened` navigates.
- [ ] **Gate 1 acceptance**: toggle visible + persists per conversation; all 5 Ralph screens reachable; status strip renders for a running loop; `flutter analyze` + `flutter test` green.
- [ ] Define the `pockethands.question.v1` / `pockethands.answer.v1` schemas (§4) in a shared Dart model file (`services/structured_questions.dart`) + matching server-side pydantic models in an overlay module (`.pockethands-patches/v0/openhands/server/questions/models.py`).
- [ ] Add an `ask_user_question` agent tool (overlay `runtime/tools/ask_user_question.py`) that emits a `pockethands.question.v1` round and pauses the turn awaiting an answer round (reuse the pending-message / event mechanism).
- [ ] Author a microagent rule (`pockethands/.openhands/microagents/clarifying_questions.md`) encoding the §2 design rules (ask sparingly, ≤4 Qs, 2–4 options, descriptions, always allow Other, prefer one batched round). Include the **text-fallback** instruction: if you cannot call the tool, emit a fenced ```pockethands-question block with the JSON.
- [ ] Implement the **server-side text-fallback parser** (overlay `server/questions/fallback_parser.py`): scan assistant event text for the fenced block / sentinel, validate against the schema, and re-emit as a `pockethands.question.v1` event so the app renders it identically regardless of model.
- [ ] Add a server endpoint `POST /api/v1/conversation/{id}/answer-round` (overlay route) that accepts `pockethands.answer.v1` and injects the answer as the next user turn (correlated by `round_id`).
- [ ] Flutter: render question rounds inline in `chat_screen.dart` as tappable cards (single/multi-select + an always-present "Other" free-text row); on submit, POST the answer round; show the chosen answers as a normal user bubble. Stable keys `ValueKey('question-card-<round_id>')`.
- [ ] Tests: parser unit tests (tool-call path AND text-fallback path across a "won't-call-tools" mock model), Flutter widget test for single + multi + Other, an isolation test (answer round scoped to the caller's conversation only).
- [ ] **Gate 2 acceptance**: with a tool-calling model AND a non-tool-calling model, a deliberately-ambiguous request produces an identical structured card; answering resumes the turn; no cross-user/cross-conversation leakage.
- [ ] Add overlay endpoint `POST /api/v1/ralph/synthesize` (`server/routes/ralph.py`, perm `ralph:start`): body = `{message, conversation_id, selected_repository?}`. It runs a **synthesis agent turn** (uses the user's active LLM profile) with a prompt that converts the message into a checkbox PRD (must contain `- [ ]` tasks so it passes `_require_checkboxes()`), inferring a sensible title + a TL;DR + a tracker.
- [ ] Synthesis prompt asset (`pockethands/.openhands/microagents/ralph_synthesis.md` + an overlay prompt) that: (a) produces a complete checkbox PRD from a possibly-vague request, (b) if `ralph_mode_ask_if_ambiguous` and the request is genuinely ambiguous, FIRST emits a `pockethands.question.v1` round (reusing Phase 2) of 1–4 questions, waits for answers, THEN synthesizes. Ask ONLY for materially- decision-changing gaps (per §2 rules) — never for things the synthesis can reasonably default.
- [ ] On synthesis success, the endpoint **auto-calls** the existing `/api/v1/ralph/start` with the generated PRD (base64), `runner_kind = ralph_mode_default_runner_kind` (default `openhands-conversation`), the user's `default_ralph_runner_profile`, and the inbound JWT as `RALPH_OH_JWT`. Returns `{ralph_project_id, prd_markdown, asked_questions: bool}`.
- [ ] Persist the synthesized PRD so the app can fetch it for "View PRD" (store alongside the loop's `.ralph/prd.md`; expose via existing `GET /api/v1/ralph/status` or a small `GET /ralph/prd` overlay).
- [ ] Flutter: in Ralph mode, `_send()` routes to `RalphApi.synthesize` (new client method) instead of `SendMessageService.send`. Show a "Drafting a plan…" bubble; render any returned question round inline (Phase 2 widget); on completion show the Ralph status strip + a **"View PRD"** button opening a markdown sheet. Do NOT show the PRD unless tapped.
- [ ] Confirm multiple concurrent loops: starting Ralph from a 2nd conversation while one runs must spawn an independent loop (supervisor already supports 0..N per user — verify, don't rebuild).
- [ ] Tests: server test that a vague message yields a checkbox-valid PRD and auto-starts; that an ambiguous message asks first; Flutter test that Ralph-mode send shows the strip + View-PRD; concurrency test (2 conversations → 2 loops, isolated state).
- [ ] **Gate 3 acceptance**: typing a plain request in Ralph mode synthesizes a PRD, optionally asks 1–4 questions, auto-starts a loop using the user's own model, never shows the PRD unprompted, and View-PRD reveals it; 2 concurrent loops stay isolated.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
