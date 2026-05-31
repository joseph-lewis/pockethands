# POCKETHANDS_RALPH_MODE_AND_LEARNED_ORACLE

> Turn PocketHands' chat into a **two-mode** experience — **Agent mode**
> (normal turn-by-turn coding, the default) and **Ralph Wiggum Loops
> mode** (the user types a plain, possibly-vague request; we synthesize a
> PRD; we auto-start an autonomous Ralph loop on it). Switchable mid-chat.
> Backed by (1) native structured **clarifying questions** in normal chat,
> (2) a message→PRD **synthesis** step that asks 1–4 questions only when
> genuinely ambiguous, and (3) a **per-user Learned Oracle** that auto-
> answers in-loop questions in *the user's own learned style* with a
> calibrated confidence score, pushing low-confidence questions to the
> user (real-time in chat if open, else async + push). Everything stays
> isolated per PocketHands user (`github:<id>` / per-user docker sandbox).

---

> **Naming note (post-GOCODE_REBRAND):** The product is user-visibly
> **GoCode** after the rebrand PRD runs. All *internal identifiers* remain
> `pockethands` on purpose — the Dart package (`name: pockethands` /
> `package:pockethands/...`), the repo directory `pockethands/`, the server
> overlay dir `.pockethands-patches/`, the bundle id
> `com.jeltechsolutions.pockethands`, and the `docs/POCKETHANDS_*.md`
> filenames are all deliberately KEPT by GOCODE_REBRAND §2/§7/§8. Therefore
> **every file path in this PRD is correct as written** — do not "fix"
> `pockethands/...` or `.pockethands-patches/...` paths to `gocode/...`.
> Where this PRD's prose says "PocketHands", read it as the GoCode product;
> any user-facing copy you add should say "GoCode".

---

## 0. TL;DR (for the reviewer who skims)

- **Today**: Ralph is fully built server-side (11 `/api/v1/ralph/*`
  endpoints, `RalphSupervisor` runs 0..N loops per user, the
  `openhands-conversation` runner drives each iter as a user-turn into
  the caller's own JWT-isolated sandbox with their model). The Flutter
  app has a complete `RalphApi` client + 5 screens + question cards —
  **but they're orphaned** (nothing routes to them; `/ralph*` slash
  commands only show a SnackBar). There is **no mode concept** in the
  composer. The in-loop oracle exists but is **stateless** (fixed rules:
  PRD-wins → stack-idioms → reversibility → minimal-scope → default-
  guess), with no memory of the user's past decisions.
- **Problem**: (a) Users must hand-author a checkbox PRD and type slash
  commands to use Ralph — there's no first-class UX. (b) Normal chat
  agents don't surface structured clarifying questions to the app. (c)
  The oracle doesn't *learn* — it can't answer "the way this user would"
  and re-asks the same class of question forever.
- **Fix** (one PRD, 5 hard-gated phases):
  1. **Phase 1 — Mode UI**: Add an Agent / Ralph **mode toggle** to the
     composer (default Agent). Wire the orphaned Ralph screens (stream,
     dashboard, progress, queue, archives) behind real routes + entry
     points. Switchable mid-conversation.
  2. **Phase 2 — Native clarifying questions in Agent mode**: An
     `ask_user_question` agent tool + microagent rule + a **server-side
     text-fallback parser** so *every* OpenHands model can ask structured
     questions reliably. App renders them as tappable cards with an
     auto "Other" free-text escape hatch.
  3. **Phase 3 — Message→PRD synthesis + auto-start**: In Ralph mode, a
     plain request is turned into a checkbox PRD by a synthesis agent
     turn; it asks 1–4 questions ONLY if genuinely ambiguous; then it
     auto-starts a Ralph loop (runner `openhands-conversation`) WITHOUT
     showing the PRD. A "View PRD" button reveals it on demand.
  4. **Phase 4 — Learned Oracle (per-user)**: A per-user decision store
     under `/.openhands/users/github:<id>/oracle/`. Every resolved
     question (oracle-auto-answered OR human-answered) is recorded with
     features + outcome. A **hybrid** confidence engine (feature signals
     blended with semantic recall of nearest past decisions) decides
     whether to auto-answer in the user's style or escalate.
  5. **Phase 5 — Escalation routing + threshold settings**: Below the
     `oracle_autoanswer_confidence_threshold` (default **0.85**), the
     loop escalates: push to live chat as an `ask_user_question` card if
     the app is open, else pause the loop + send a push + surface on the
     Ralph dashboard for async answering. Threshold + behavior are
     per-user settings.
- **Non-negotiable**: per-user isolation. The oracle store, learned
  decisions, and any embeddings are keyed on `github:<id>` and live in
  the user's namespace / sandbox. Two users NEVER share oracle memory.
- **Default runner** for chat-launched loops: `openhands-conversation`
  (uses the user's "Default Ralph Wiggums Loop Model" / active LLM
  profile — no Claude/Anthropic dependency).

---

## 0.1 Glossary / named knobs (so future edits are unambiguous)

These names are STABLE. When the human says "change the oracle
threshold", it means `oracle_autoanswer_confidence_threshold`.

| Name | Type | Default | Where it lives | Meaning |
|---|---|---|---|---|
| `oracle_autoanswer_confidence_threshold` | float 0–1 | **0.85** | per-user `settings.json` | Min blended confidence for the Learned Oracle to auto-answer instead of escalating to the human. |
| `oracle_learning_enabled` | bool | `true` | per-user `settings.json` | Master switch for recording + using learned decisions. |
| `ralph_mode_ask_if_ambiguous` | bool | `true` | per-user `settings.json` | Whether message→PRD synthesis may ask 1–4 questions before auto-starting. |
| `ralph_mode_default_runner_kind` | enum | `openhands-conversation` | per-user `settings.json` | Runner kind for chat-launched Ralph loops. |
| `oracle_escalation_mode` | enum(`both`/`chat`/`async`) | `both` | per-user `settings.json` | Where low-confidence questions go. |
| `default_ralph_runner_profile` | string\|null | null | per-user `settings.json` (EXISTS) | "Default Ralph Wiggums Loop Model". |

---

## 1. Current-state inventory (what we build ON, verbatim file refs)

Read these before touching anything; the plumbing is mostly there.

### 1.1 Server overlay (`.pockethands-patches/v0/openhands/`)

- `server/routes/ralph.py` — 11 endpoints, `prefix=/api/v1/ralph`:
  `POST /start` (perm `ralph:start`, requires base64 PRD **with `- [ ]`
  checkboxes** — `_require_checkboxes()` returns HTTP 422
  `no_tracker_checkboxes` otherwise), `GET /status`, `GET /progress`,
  `GET /stream` (SSE), `POST /stop`, `POST /answer` (writes
  `.ralph/questions/answered/`, moves `pending/`→`resolved/`),
  `GET /queue`, `POST /queue/add|remove|clear`, `GET /review`.
  `ralph_start` defaults `runner_kind='openhands-conversation'` for
  server/phone-launched loops and threads the inbound 30-day JWT as
  `RALPH_OH_JWT` (never persisted/logged).
- `server/services/ralph_supervisor.py` — `RalphSupervisor`: process
  manager owning 0..N loops per user; file-derived state from
  `.ralph/state.json` + `queue.json`; shells out to vendored bash on WSL
  (`/home/claude/openhands-ralph/bin`: `ralph_init.sh`, `ralph_run.sh`,
  `report.sh`, `ralph_stream.sh`); Unix-socket control plane; HALT
  statuses include `awaiting_human`, `blocked`, `paused_oracle_failures`.
- `server/auth/permissions.py` — `ralph:*` allow-list
  (`require_ralph_permission`).
- `app_server/ralph_runner_profile.py` — reads
  `default_ralph_runner_profile`.
- `runtime/tools/ralph.py` — 11 MCP tool wrappers an in-chat agent can
  call (`ralph_start`, `ralph_answer`, …).
- `server/auth/github_oauth_user_auth.py` — identity = JWT
  `sub: github:<id>` (regex-validated); per-user Settings/Secrets stores
  + per-user docker sandbox fall out of `get_user_id()`. **This is the
  isolation anchor every new per-user store must reuse.**
- `app_server/app_conversation/app_conversation_service_base.py` —
  conversation start state machine; `app_server/pending_messages/
  pending_message_service.py` — per-user-scoped queued "user turn" store.

### 1.2 Mac/WSL Ralph scripts (`.cursor/skills/ralph/`)

- `scripts/_loop_inner.sh` — the loop body; dispatches on `runner.kind`;
  on ambiguity writes `.ralph/questions/pending/Q-<UTC>.md`, exits
  `RALPH_QUESTION`; auto-escalates 3× `RALPH_ITER_FAIL` and `RALPH_BLOCKED`.
- `scripts/ralph_answer_question.sh` — **the current (stateless) oracle
  driver**; picks oldest pending Q, runs an oracle agent turn, writes
  `answered/`. This is what Phase 4 makes *learned*.
- `prompts/oracle.md` — current oracle decision principles + "I cannot
  decide is not allowed" rule. Phase 4 augments this prompt with the
  user's learned-decision context.
- `prompts/loop_body.md` — per-iter prompt incl. the NO-QUESTIONS rule
  (iter agent never calls `AskQuestion`; writes a question file instead).
- `scripts/ralph_runner_openhands.sh` — the `openhands-conversation`
  per-iter + oracle runner (curl+jq+JWT against `/app-conversations`).

### 1.3 Flutter app (`pockethands/lib`)

- `features/conversations/chat_screen.dart` — composer + 2s event poll;
  `_send()` (line ~1307) intercepts `/ralph*` via `SlashCommandParser`;
  `_handleSlashCommand` only shows a SnackBar (discards `StreamOpened`).
  **No mode concept anywhere.**
- `services/ralph_api.dart` — complete typed `RalphApi`
  (start/status/progress/stream/stop/answer/queue*/review) + models
  incl. `RalphPendingQuestion`, `RalphQuestionRecord`
  (`oracleConfidence`, `sentinelVerdict`).
- `screens/ralph_{dashboard,stream,progress,queue,archives}_screen.dart`
  + `widgets/ralph_status_tile.dart` — **built, ORPHANED** (no routes,
  no entry points). Dashboard has a read-only `_PendingQuestionsCard`.
- `features/settings/llm_profiles/llm_profiles_screen.dart` —
  `DefaultRalphRunnerProfileTile` ("Default Ralph Wiggums Loop Model")
  + `RalphRunnerProfileController` writing `default_ralph_runner_profile`.
- `features/settings/system_prompt/settings_service.dart` —
  `UserSettings.fromJson` / `updateField` (PATCH `/settings`); the home
  for the new named knobs in §0.1.
- `features/conversations/send_message_service.dart` —
  `POST /api/v1/app-conversations/{id}/send-message` (normal send).

### 1.4 What is genuinely NET-NEW (not just wiring)

1. Message→PRD synthesis (nothing turns a free-form message into a
   checkbox PRD today).
2. Native structured clarifying-questions surfaced to the app from
   normal Agent-mode conversations (incl. a model-agnostic text-fallback
   parser).
3. The **Learned Oracle**: per-user decision store + hybrid confidence
   engine + escalation routing.
4. The composer **mode toggle** + mid-chat switching.

---

## 2. Research basis — how Cursor & Claude do clarifying questions

This is the bar we match (verified 2026-05-30). It directly informs the
question-tool contract in Phases 2 & 3.

- **Claude `AskUserQuestion`**: 1–4 questions/call, each 2–4 options,
  `header` ≤12 chars, options carry `{label, description}`, `multiSelect`
  bool, and an **"Other" free-text option is added automatically**. The
  host pauses execution until the user answers (a `canUseTool`-style
  callback). Models can't add their own free questions to the flow — the
  app supplies the rendering + free-text escape hatch.
- **Cursor (2.1+, Nov 2025)**: Plan Mode auto-asks **3–5 targeted
  questions** at decision points where multiple valid approaches exist,
  via an interactive picker. Reported impact: **−34% errors, −42%
  back-and-forth**. Press Shift+Tab to enter Plan Mode; clarify; review
  an editable plan; click Build → executes in Agent mode.
- **Model dependence is real**: `AskUserQuestion`/`AskQuestion` fire
  reliably with Opus/Sonnet 4.x, GPT-5.3-Codex, Haiku 4.5; they are
  **flaky or non-firing with some other models** (e.g. composer-1.5
  community reports). **Implication for us**: because OpenHands users can
  configure ANY model, we MUST NOT assume native tool-calling for
  questions. We provide BOTH (a) a first-class `ask_user_question` tool +
  a strong microagent rule, AND (b) a **server-side text-fallback parser**
  that extracts a structured question from plain assistant text when the
  model won't call the tool. (Phase 2.)

**Design rules we adopt (verbatim intent):**
- Ask **sparingly** — only when there are genuinely multiple valid
  approaches or missing info that materially changes the output. Never
  ask about trivially-reversible or PRD-answered things.
- Always provide an **"Other / type my own"** free-text escape hatch.
- Cap at **4 questions per turn**, **2–4 options each**, with a
  `description` per option explaining the trade-off.
- Prefer one batched round over drip-feeding questions.

---

## 3. Target UX (what the user sees)

### 3.1 Composer mode toggle (Phase 1)

- A segmented control / pill at the left of the composer (next to the
  model badge): **`Agent`** (default) ⇄ **`Ralph`**. Icon for Ralph:
  `smart_toy` / loop glyph. Tooltip on Ralph: "Describe what you want —
  I'll write a plan and build it autonomously in a Ralph Wiggum loop."
- Mode is **per-conversation**, persisted locally (extend
  `composer_draft_store.dart` pattern) AND echoed to the server turn so
  the agent knows which behavior to run. Switchable **mid-chat** — the
  next message obeys the currently-selected mode.
- When **Ralph** is active and a loop is running for this conversation,
  the composer shows a compact inline **Ralph status strip** (reuse
  `RalphStatusTile`) with: iter N/MAX, status, a live "stream" affordance,
  a "View PRD" button, and a "Stop" button.

### 3.2 Sending in Ralph mode (Phase 3)

1. User types a plain request ("add dark mode toggle to settings") and
   sends.
2. App shows an inline "Drafting a plan…" bubble.
3. If `ralph_mode_ask_if_ambiguous` and the request is genuinely
   ambiguous → 1–4 structured question cards appear inline (same widget
   as Phase 2). User taps answers (or "Other").
4. The PRD is synthesized and a Ralph loop **auto-starts** — the PRD is
   **NOT shown** by default. A persistent **"View PRD"** button reveals
   the markdown in a sheet on demand.
5. The Ralph status strip + live stream become available in-chat.

### 3.3 Clarifying questions in Agent mode (Phase 2)

- During a normal Agent-mode turn, if the agent needs input it renders
  **question cards** inline in the chat (multi-choice + "Other"). User
  taps; the answer is sent back as the next user turn; the agent resumes.

### 3.4 In-loop questions → escalation (Phases 4–5)

- While a Ralph loop runs, questions are first handled by the **Learned
  Oracle**. If confidence ≥ `oracle_autoanswer_confidence_threshold`, it
  auto-answers silently (visible later in the progress report with the
  confidence %). If below threshold, per `oracle_escalation_mode`:
  - **chat**: a question card appears in the live chat; answering resumes
    the loop immediately.
  - **async**: the loop pauses (`awaiting_human`), a **push notification**
    fires, and the question surfaces on the Ralph **dashboard** to answer
    later.
  - **both** (default): chat card if the app/conversation is open, else
    pause + push + dashboard.

---

## 4. The structured-question contract (shared by Phases 2, 3, 5)

ONE schema for every question surface (agent clarifying, synthesis,
in-loop escalation) so the Flutter widget is built once.

```jsonc
// A "question round" — emitted by the agent (tool call) OR parsed from text.
{
  "schema": "pockethands.question.v1",
  "round_id": "qr_<uuid>",            // correlates answers back
  "origin": "agent_clarify" | "ralph_synthesis" | "ralph_inloop",
  "conversation_id": "<id>",
  "ralph_project_id": "<id|null>",     // set for ralph_inloop
  "questions": [
    {
      "id": "q1",
      "header": "Storage",             // <=12 chars (Claude parity)
      "prompt": "Where should drafts persist?",
      "multiSelect": false,
      "options": [
        { "id": "o1", "label": "Local only",
          "description": "shared_preferences; lost on reinstall" },
        { "id": "o2", "label": "Server-synced",
          "description": "survives reinstall; needs an endpoint" }
      ],
      "allowOther": true               // app always renders a free-text row
    }
  ]
}
```

```jsonc
// The answer payload (app → server).
{
  "schema": "pockethands.answer.v1",
  "round_id": "qr_<uuid>",
  "answers": [
    { "question_id": "q1",
      "selected_option_ids": ["o2"],
      "other_text": null }            // or free-text when "Other" chosen
  ]
}
```

**Server-side text-fallback parser (Phase 2.4):** when a model does NOT
call the `ask_user_question` tool but emits a fenced block tagged
` ```pockethands-question ` (or a clearly-delimited
`<<<POCKETHANDS_QUESTION>>> … <<<END>>>` sentinel) in its assistant text,
the server extracts and re-emits it as a `pockethands.question.v1` round.
The microagent rule (Phase 2.2) instructs models to emit exactly that
block when they can't call the tool. This is the belt-and-braces path the
user approved so EVERY model can ask questions.

---

## 5. The Learned Oracle — design (Phase 4)

### 5.1 Per-user storage (isolated)

Root: `/.openhands/users/github:<id>/oracle/` (mirrors the existing
per-user Settings/Secrets file-store pattern anchored on
`get_user_id()`; survives container restarts; NEVER shared across users).

```
oracle/
  decisions.jsonl        # append-only log of resolved questions (records below)
  index/                 # optional local vector index for semantic recall
  calibration.json       # rolling stats for confidence calibration (Brier etc.)
```

A **decision record** (one JSONL line per resolved question):

```jsonc
{
  "id": "dec_<uuid>",
  "ts": "<UTC>",
  "project_id": "<id>",                // learns ACROSS projects, tagged by project
  "question_text": "...",
  "category": "naming|dependency|architecture|scope|ux|data|...",
  "options_presented": ["...","..."],
  "features": {                        // the signals the engine weights
    "reversibility": 0.0-1.0,          // 1 = trivially reversible
    "scope": 0.0-1.0,                  // blast radius
    "risk_reward": 0.0-1.0,            // user-mentioned risk/reward framing
    "prd_constrained": true|false,     // PRD already implied an answer
    "stack_idiomatic_choice": "..."
  },
  "answer": { "chosen": "...", "free_text": null },
  "answered_by": "oracle|human",       // ground truth source
  "oracle_predicted": "...",           // what the oracle WOULD have picked
  "oracle_confidence": 0.0-1.0,        // its confidence at decision time
  "human_overrode": true|false,        // oracle pred != human answer
  "embedding_ref": "vec_<id>|null"
}
```

`human_overrode` is the gold training signal: when the human picks
something different from the oracle's prediction, that pair is weighted
heavily in future recall + recalibration.

### 5.2 Hybrid confidence engine (the % the user asked for)

`confidence = blend(feature_score, recall_score)` →
`oracle_autoanswer_confidence_threshold` gate.

- **Feature signals** (explainable, tunable weights in `calibration.json`):
  - `reversibility` ↑ → confidence ↑ (cheap-to-undo decisions are safe to
    auto-answer). This is the **risk/reward** axis the user described.
  - `scope` ↑ → confidence ↓ (wide blast radius → ask).
  - `prd_constrained` true → confidence ↑ (PRD already implies it).
  - `category` base-rate: per-category historical agreement rate
    (e.g. naming questions: user agrees 95% → high base confidence).
- **Semantic recall**: embed the new question; find K nearest past
  decisions for THIS user. If the nearest neighbors are tight and
  consistent (low variance, same chosen option), `recall_score` ↑ and the
  predicted answer = the consistent neighbor choice. Sparse/contradictory
  neighbors → `recall_score` ↓.
- **Blend**: `confidence = w_f * feature_score + w_r * recall_score`,
  clamped 0–1, then **calibrated** against the user's historical
  oracle-vs-human agreement (so 0.85 actually means ~85% likely-correct).
- **Cold start**: with <N decisions for a user, fall back to the existing
  stateless rules from `prompts/oracle.md` and use a conservative
  confidence ceiling so it asks more early (the user picked 0.85 default
  but expects more questions while it learns — the calibration ceiling
  delivers that without changing the named knob).

### 5.3 Where it plugs in

- The bash oracle driver (`ralph_answer_question.sh`) and/or the
  `openhands-conversation` oracle arm gains a pre-step: call a new
  server endpoint `POST /api/v1/oracle/predict` (per-user, JWT) with the
  question + extracted features. Server returns `{predicted, confidence,
  nearest_refs}`. If `confidence >= threshold` → auto-answer with
  `predicted` (and record it). Else → escalate (Phase 5).
- Every resolution (auto or human) calls `POST /api/v1/oracle/record`
  to append the decision + update calibration. `prompts/oracle.md` is
  augmented to include the `nearest_refs` as `<USER_PAST_DECISIONS>` so
  even the LLM-side reasoning sees the user's style.

---

## 6. Implementation plan — phased tasks (Ralph-runnable)

> Hard phase gates: each phase must pass its acceptance test before the
> next begins. Server Python changes are **overlay patches** under
> `.pockethands-patches/v0/` (NEVER edit backend Python directly on the
> Mac — AGENTS.md rule 1). Flutter changes are in `pockethands/`.

### Phase 1 — Composer mode toggle + wire orphaned Ralph screens

- [ ] Add a `ComposerMode { agent, ralph }` enum + per-conversation
      state (Riverpod provider keyed by conversation id), persisted via
      the `composer_draft_store.dart` pattern (new key
      `mode:<conversationId>`, default `agent`).
- [ ] Add an `Agent ⇄ Ralph` segmented toggle to the composer in
      `chat_screen.dart`, left of the model badge, with tooltip + a11y
      labels and stable `ValueKey('composer-mode-toggle')`.
- [ ] Allow switching mode **mid-conversation**; the next `_send()` reads
      the current mode.
- [ ] Add GoRoutes in `app.dart` for the 5 Ralph screens
      (`/ralph/dashboard`, `/ralph/stream`, `/ralph/progress`,
      `/ralph/queue`, `/ralph/archives`), each taking a `projectId`
      (= conversation id) param.
- [ ] Replace the SnackBar-only `_handleSlashCommand` `StreamOpened`
      branch so it pushes `RalphStreamScreen` (real navigation).
- [ ] Mount a compact inline **Ralph status strip** (reuse
      `RalphStatusTile`) in the composer area, shown only when a loop is
      running for this conversation; include View-PRD / Stream / Stop
      affordances.
- [ ] Add an entry point to the Ralph dashboard from the chat app-bar
      overflow menu and from `home_body.dart`.
- [ ] Tests: widget test for the toggle (default agent, switch persists),
      route tests for the 5 screens, a test that `StreamOpened` navigates.
- [ ] **Gate 1 acceptance**: toggle visible + persists per conversation;
      all 5 Ralph screens reachable; status strip renders for a running
      loop; `flutter analyze` + `flutter test` green.

### Phase 2 — Native structured clarifying questions in Agent mode

- [ ] Define the `pockethands.question.v1` / `pockethands.answer.v1`
      schemas (§4) in a shared Dart model file
      (`services/structured_questions.dart`) + matching server-side
      pydantic models in an overlay module
      (`.pockethands-patches/v0/openhands/server/questions/models.py`).
- [ ] Add an `ask_user_question` agent tool (overlay
      `runtime/tools/ask_user_question.py`) that emits a
      `pockethands.question.v1` round and pauses the turn awaiting an
      answer round (reuse the pending-message / event mechanism).
- [ ] Author a microagent rule
      (`pockethands/.openhands/microagents/clarifying_questions.md`)
      encoding the §2 design rules (ask sparingly, ≤4 Qs, 2–4 options,
      descriptions, always allow Other, prefer one batched round). Include
      the **text-fallback** instruction: if you cannot call the tool,
      emit a fenced ```pockethands-question block with the JSON.
- [ ] Implement the **server-side text-fallback parser** (overlay
      `server/questions/fallback_parser.py`): scan assistant event text
      for the fenced block / sentinel, validate against the schema, and
      re-emit as a `pockethands.question.v1` event so the app renders it
      identically regardless of model.
- [ ] Add a server endpoint `POST /api/v1/conversation/{id}/answer-round`
      (overlay route) that accepts `pockethands.answer.v1` and injects
      the answer as the next user turn (correlated by `round_id`).
- [ ] Flutter: render question rounds inline in `chat_screen.dart` as
      tappable cards (single/multi-select + an always-present "Other"
      free-text row); on submit, POST the answer round; show the chosen
      answers as a normal user bubble. Stable keys
      `ValueKey('question-card-<round_id>')`.
- [ ] Tests: parser unit tests (tool-call path AND text-fallback path
      across a "won't-call-tools" mock model), Flutter widget test for
      single + multi + Other, an isolation test (answer round scoped to
      the caller's conversation only).
- [ ] **Gate 2 acceptance**: with a tool-calling model AND a
      non-tool-calling model, a deliberately-ambiguous request produces
      an identical structured card; answering resumes the turn; no
      cross-user/cross-conversation leakage.

### Phase 3 — Message→PRD synthesis + auto-start (the headline feature)

- [ ] Add overlay endpoint `POST /api/v1/ralph/synthesize`
      (`server/routes/ralph.py`, perm `ralph:start`): body = `{message,
      conversation_id, selected_repository?}`. It runs a **synthesis
      agent turn** (uses the user's active LLM profile) with a prompt
      that converts the message into a checkbox PRD (must contain `- [ ]`
      tasks so it passes `_require_checkboxes()`), inferring a sensible
      title + a TL;DR + a tracker.
- [ ] Synthesis prompt asset
      (`pockethands/.openhands/microagents/ralph_synthesis.md` + an
      overlay prompt) that: (a) produces a complete checkbox PRD from a
      possibly-vague request, (b) if `ralph_mode_ask_if_ambiguous` and
      the request is genuinely ambiguous, FIRST emits a
      `pockethands.question.v1` round (reusing Phase 2) of 1–4 questions,
      waits for answers, THEN synthesizes. Ask ONLY for materially-
      decision-changing gaps (per §2 rules) — never for things the
      synthesis can reasonably default.
- [ ] On synthesis success, the endpoint **auto-calls** the existing
      `/api/v1/ralph/start` with the generated PRD (base64),
      `runner_kind = ralph_mode_default_runner_kind`
      (default `openhands-conversation`), the user's
      `default_ralph_runner_profile`, and the inbound JWT as
      `RALPH_OH_JWT`. Returns `{ralph_project_id, prd_markdown,
      asked_questions: bool}`.
- [ ] Persist the synthesized PRD so the app can fetch it for "View PRD"
      (store alongside the loop's `.ralph/prd.md`; expose via existing
      `GET /api/v1/ralph/status` or a small `GET /ralph/prd` overlay).
- [ ] Flutter: in Ralph mode, `_send()` routes to `RalphApi.synthesize`
      (new client method) instead of `SendMessageService.send`. Show a
      "Drafting a plan…" bubble; render any returned question round
      inline (Phase 2 widget); on completion show the Ralph status strip
      + a **"View PRD"** button opening a markdown sheet. Do NOT show the
      PRD unless tapped.
- [ ] Confirm multiple concurrent loops: starting Ralph from a 2nd
      conversation while one runs must spawn an independent loop
      (supervisor already supports 0..N per user — verify, don't rebuild).
- [ ] Tests: server test that a vague message yields a checkbox-valid PRD
      and auto-starts; that an ambiguous message asks first; Flutter test
      that Ralph-mode send shows the strip + View-PRD; concurrency test
      (2 conversations → 2 loops, isolated state).
- [ ] **Gate 3 acceptance**: typing a plain request in Ralph mode
      synthesizes a PRD, optionally asks 1–4 questions, auto-starts a
      loop using the user's own model, never shows the PRD unprompted,
      and View-PRD reveals it; 2 concurrent loops stay isolated.

---

> **── ENHANCEMENT ADDENDUM (2026-05-31) ──**
> Phases 4–8 below were appended after the loop started building Phases
> 1–3. The TL;DR §0 always promised a Learned Oracle (Phase 4) and
> escalation routing (Phase 5) but their task checklists were never
> written into §6 — this addendum supplies them, PLUS three net-new
> phases the human explicitly requires: **Phase 6** wires the
> already-built (but DARK) FCM push module into the LIVE app server,
> **Phase 7** adds the missing Flutter call-sites + unifies the two
> disconnected push systems so ralph events ALSO push, and **Phase 8**
> is the end-to-end Android verification gate. The single hard
> requirement driving 6–8: *every* coding task — normal chat AND ralph
> loops — must push to the user's Android phone on **questions, halts,
> and completions**. Phases keep the same hard-gate discipline: a phase
> must pass its acceptance gate before the next starts.

### Phase 4 — Learned Oracle (per-user decision memory)

> Builds the §5 design. Server work = overlay patches; the bash oracle
> driver gains a pre-step that calls the new endpoints. Per-user
> isolation (§5.1, AGENTS.md rule 3) is the top correctness invariant —
> write the isolation test FIRST.

- [ ] Add overlay module `.pockethands-patches/v0/openhands/server/oracle/`
      with `__init__.py` + a 10-line `README.md` describing the per-user
      store layout (`/.openhands/users/github:<id>/oracle/` — `decisions.jsonl`,
      `index/`, `calibration.json`) anchored on `get_user_id()` from
      `server/auth/github_oauth_user_auth.py` (the isolation anchor §1.1).
- [ ] Write `server/oracle/store.py`: append-only `decisions.jsonl`
      reader/writer keyed by `user_id` (JWT `sub` ONLY). One decision
      record per the §5.1 schema. `read_decisions(user_id)` and
      `append_decision(user_id, record)`. Path is derived from
      `get_user_id()` — a body/query `user_id` MUST be rejected. Survives
      container restarts (lives in the per-user settings file-store root).
- [ ] Write `server/oracle/features.py`: pure functions extracting the
      §5.1 `features` block from a question (`reversibility`, `scope`,
      `risk_reward`, `prd_constrained`, `stack_idiomatic_choice`) +
      a `category` classifier (`naming|dependency|architecture|scope|ux|data`).
      Deterministic + unit-testable with fixture questions.
- [ ] Write `server/oracle/calibration.py`: rolling `calibration.json`
      stats — per-category historical agreement rate + a Brier-score
      tracker of oracle-vs-human outcomes. `update(record)` recomputes
      after each resolution. Used to calibrate the blended confidence so
      "0.85" empirically means ~85% likely-correct (§5.2).
- [ ] Write `server/oracle/engine.py`: the hybrid confidence engine (§5.2).
      `predict(user_id, question) -> {predicted, confidence, nearest_refs}`.
      `confidence = w_f*feature_score + w_r*recall_score`, clamped 0–1,
      then calibrated. Semantic recall: embed the question, find K nearest
      past decisions FOR THIS USER (tight+consistent neighbours ↑ recall).
      **Cold-start**: with `< N` decisions, fall back to the existing
      stateless `prompts/oracle.md` rules + a conservative confidence
      ceiling so it asks MORE while learning (§5.2 cold-start).
- [ ] Embeddings: use the user's active LLM-profile embedding endpoint if
      available, else a local deterministic embedding (hashing/MiniLM-style)
      so the engine works with ANY model and needs no extra credentials.
      Index is per-user under `oracle/index/` (NEVER shared).
- [ ] Add overlay endpoint `POST /api/v1/oracle/predict`
      (`server/routes/oracle.py`, new router, perm `ralph:answer` reused
      or new `oracle:predict`): JWT-gated, body = the question round +
      extracted features; returns `{predicted, confidence, nearest_refs}`.
      `user_id` from `sub` ONLY.
- [ ] Add overlay endpoint `POST /api/v1/oracle/record`: appends a
      resolved decision (auto OR human) + triggers `calibration.update`.
      Records `answered_by`, `oracle_predicted`, `oracle_confidence`,
      `human_overrode` (the gold training signal §5.1).
- [ ] Wire the router in the LIVE app: add `app.include_router(oracle_router)`
      to `.pockethands-patches/v0/openhands/app_server/app.py` following the
      existing `include_router` precedent (e.g. the transcription_router
      block at app.py L163-169). **NOT** `server/app.py` (deprecated shim).
- [ ] Augment the bash oracle driver: `.cursor/skills/ralph/scripts/
      ralph_answer_question.sh` AND the `openhands-conversation` oracle arm
      gain a pre-step — call `POST /api/v1/oracle/predict` (with `RALPH_OH_JWT`).
      If `confidence >= oracle_autoanswer_confidence_threshold` → auto-answer
      with `predicted`, then `POST /api/v1/oracle/record`. Else → escalate
      (Phase 5). Every resolution (auto or human) calls `/oracle/record`.
- [ ] Augment `.cursor/skills/ralph/prompts/oracle.md`: inject the
      `nearest_refs` as a `<USER_PAST_DECISIONS>` block so the LLM-side
      reasoning also sees the user's style (§5.3).
- [ ] Settings: add `oracle_autoanswer_confidence_threshold` (default 0.85),
      `oracle_learning_enabled` (default true) to `UserSettings`
      (`features/settings/system_prompt/settings_service.dart` + the server
      settings schema), per §0.1.
- [ ] Tests: isolation test FIRST (user A's `/oracle/predict` + `/record`
      never read/write user B's store — T-A1 style); feature-extraction
      unit tests; calibration math test; cold-start test (asks more with
      `< N` decisions); a recall test (consistent neighbours → high
      confidence + correct predicted answer).
- [ ] **Gate 4 acceptance**: with a seeded per-user decision history, a
      repeated-category question is auto-answered ≥ threshold in the user's
      learned style and recorded; a novel/high-scope question stays below
      threshold; user A and user B oracle stores are provably isolated;
      `flutter analyze` + server pytest green.

---

### Phase 5 — Escalation routing + threshold settings

> When the oracle's confidence is BELOW threshold, the loop must escalate
> to the human per `oracle_escalation_mode` (§3.4). This is the FIRST half
> of "ralph questions notify the device" — the push transport itself is
> unified in Phase 7; here we build the routing + the in-chat card path +
> the pause/resume + the dashboard async-answer surface.

- [ ] Settings: add `oracle_escalation_mode` enum (`both`/`chat`/`async`,
      default `both`) to `UserSettings` (§0.1). Surface it in the LLM
      Profiles / Ralph settings area with a clear description of each mode.
- [ ] Server: in the oracle pre-step (Phase 4), when `confidence < threshold`,
      branch on `oracle_escalation_mode`:
      - **chat**: emit a `pockethands.question.v1` round (origin
        `ralph_inloop`, `ralph_project_id` set) into the conversation's
        event stream so the live chat renders a question card (reuse the
        Phase 2 widget + `POST /conversation/{id}/answer-round`). Answering
        resumes the loop immediately (write to `.ralph/questions/answered/`,
        move `pending/`→`resolved/`, then `POST /oracle/record`).
      - **async**: the loop transitions to HALT status `awaiting_human`
        (the supervisor already has this status, §1.1), fires a push
        (Phase 7 transport), and the question surfaces on the Ralph
        dashboard `_PendingQuestionsCard` for later answering.
      - **both** (default): chat card if the conversation/app is open
        (detect via an "app online" signal — reuse the existing event-poll
        presence or a last-seen heartbeat), else async (pause + push +
        dashboard).
- [ ] Make the dashboard `_PendingQuestionsCard` (currently read-only,
      §1.3) INTERACTIVE: render each pending question as the same Phase 2
      card; submitting calls `POST /api/v1/ralph/answer` (exists) which
      resumes the paused loop. Add a `RalphApi.answerQuestion` round-aware
      path if the existing `/answer` is too thin.
- [ ] Detect "app/conversation open" reliably: add a lightweight
      `POST /api/v1/presence/heartbeat` (or reuse the chat event-poll as
      an implicit heartbeat) so the `both` branch can decide chat-vs-async
      deterministically. Default to async if presence is unknown (so a
      question is NEVER silently dropped).
- [ ] Flutter: when a `ralph_inloop` question round arrives in the active
      conversation, render it inline exactly like Phase 2 (same widget,
      `ValueKey('question-card-<round_id>')`); answering posts the answer
      round and shows a confirmation bubble. The Ralph status strip
      reflects `awaiting_human` while paused.
- [ ] Tests: routing test (below-threshold + each escalation mode →
      correct branch); a chat-resume test (answer round resumes the loop);
      an async-pause test (loop status flips to `awaiting_human`, a push
      is enqueued, dashboard shows the question); a "presence unknown →
      async" test (never drop a question).
- [ ] **Gate 5 acceptance**: a low-confidence in-loop question with mode
      `chat` shows a live card that resumes the loop on answer; with mode
      `async` the loop pauses, a push is enqueued (asserted via the Phase 7
      dispatcher mock), and the dashboard shows the question; `both`
      picks chat when present, async when absent; no question is ever
      dropped; tests green.

---

### Phase 6 — Wire the FCM push module into the LIVE app server

> **The single highest-leverage fix.** The entire `server/push/` module
> (dispatcher, fcm_client, hooks, routes, models — all 25 `T-FCM-S*`
> tasks) is ALREADY BUILT and unit-tested in the overlay. But its
> startup wiring lives ONLY in `.pockethands-patches/v0/openhands/server/
> app.py.patch`, and `server/app.py` is a **DEPRECATED shim** (see its
> own NOTE dated 2026-05-30, L136-143) that does NOT register routers or
> middleware at runtime. The real app is `app_server/app.py`. So today
> `/api/v1/push/device-tokens` does not exist on the live server and the
> agent-state-change hook never fires — the whole chat-finished/error/
> awaiting-input push path is DARK. This phase ports the wiring to the
> live app, exactly as the reconciler was ported (the app.py reconciler
> lifespan at L56-102 is the precedent — `on_event` is a dead no-op when
> a custom `lifespan=` is passed to `FastAPI(...)`, so use a REAL lifespan).

- [ ] Add `app.include_router(push_router)` to
      `.pockethands-patches/v0/openhands/app_server/app.py` following the
      existing `include_router` precedent (the transcription_router block
      at L163-169 is the closest model — JWT-gated, always-mounted). Import
      `from openhands.server.push.routes import router as push_router`.
      This mounts `POST /api/v1/push/device-tokens` + `/device-tokens/test`
      on the LIVE server.
- [ ] Add a REAL lifespan to `app_server/app.py` that: (a) builds the
      process-wide `PushDispatcher` (FCM client from
      `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`, DB from `POCKETHANDS_FCM_DB_PATH`),
      (b) calls `push.hooks.configure_hooks(dispatcher)`, (c) calls
      `push.hooks.register(app)` to bind `on_agent_state_change` to the
      discovered state-change surface. Append it to the `lifespans` list
      (mirror the `_per_user_reconciler_lifespan` pattern at L79-102).
      Gate on a `POCKETHANDS_FCM_ENABLED` kill-switch (default ON, but a
      missing service-account JSON degrades to a logged no-op per
      FCM_SERVER_PLAN §2.4 — NEVER crash the app).
- [ ] If `push.hooks.register()` returns `"manual"` (no dynamic surface
      found), the lifespan MUST find the live state-change call site in
      `app_server/` and invoke `on_agent_state_change(session, old, new)`
      directly from it (the hooks module's `register()` docstring + the
      candidate-surface list at hooks.py L299-302 document the resolution
      order). Record the discovered surface in the push README's verified-
      hook section (FCM_SERVER_PLAN §6.4). **This is the make-or-break
      step** — without a real call site, no `finished`/`error`/
      `awaiting_input` push will ever fire. Verify by reading the
      app_server conversation/event code, not by guessing.
- [ ] Verify the agent-state-change hook actually reaches a `finished`
      transition for an `openhands-conversation` ralph iter too (ralph
      iters ARE conversations under the hood — so a ralph loop's per-iter
      conversation finishing is also a `finished` event the hook can see).
      Document whether per-iter `finished` pushes are desirable or noisy;
      if noisy, suppress per-iter and rely on Phase 7's loop-level ralph
      pushes instead (decision recorded in the README).
- [ ] Remove/deprecate the now-redundant `server/app.py.patch` FCM wiring
      OR add a loud comment that it's superseded by the `app_server/app.py`
      wiring, so a future reader doesn't re-add it to the dead shim.
- [ ] Tests: an app-factory test that asserts `push_router` is mounted on
      the live `app_server` app (route exists) and that the lifespan builds
      a dispatcher + registers the hook (mock the FCM client); a
      "missing service-account JSON → app still boots, dispatcher is no-op"
      test; reuse the existing `tests/push/` suite unchanged.
- [ ] Update `.pockethands-patches/v0/openhands/server/push/README.md`
      with the VERIFIED live hook entry point (surface name from
      `registered_via()`) + the `app_server/app.py` wiring location.
- [ ] **Gate 6 acceptance**: on a freshly-rebuilt container,
      `POST /api/v1/push/device-tokens/test` (with a real JWT) returns 200
      and the dispatcher attempts a send; `hooks.is_registered()` is True
      and `registered_via()` names a real surface (NOT `"manual"` unless
      the manual call site is verified wired); driving any agent to
      `finished`/`error`/`awaiting_input` calls `send_for_event` exactly
      once per transition (asserted with the FCM client mocked); app boots
      cleanly with NO service-account JSON present.

---

### Phase 7 — Flutter call-sites + UNIFY the two push systems

> Two gaps remain after Phase 6: (a) the Flutter app never CALLS its own
> outbound push methods (`registerDeviceTokenWithServer`,
> `requestPermission`, `subscribeToConversation`, `wireTokenRefresh` all
> have ZERO call sites — so the server gets no tokens), and (b) ralph
> loop events use a SEPARATE push system (`server/services/ralph_push.py`
> with its own `devices.json` registry + `pockethands://ralph/<project>`
> deep-link) that NO ralph script ever invokes. The human requires ralph
> questions/halts/completions to push too. We UNIFY: ralph events route
> through the SAME `PushDispatcher` + the SAME per-user `device_tokens`
> table + the SAME `oh://conversations/<id>` deep-link scheme.

**Flutter call-sites (makes tokens reach the server):**

- [ ] In `pockethands/lib/main.dart` (after Firebase init, L80-109) and/or
      the auth controller: after sign-in, call `requestPermission()` then
      `registerDeviceTokenWithServer()` and `wireTokenRefresh()`. On
      sign-out call the unregister path. Gate behind the real-FCM impl
      (the stub fallback must no-op cleanly on iOS/web).
- [ ] In the chat controller / `chat_screen.dart`: when a conversation is
      opened, call `subscribeToConversation(conversationId)` so the
      per-conversation topic (`conversations.<id>`) is live; unsubscribe
      on close (or leave subscribed — document the choice).
- [ ] Add an Android `POST_NOTIFICATIONS` runtime permission prompt flow
      (the manifest perm exists; Android 13+ needs the runtime ask). Show
      it at a sensible moment (first sign-in or first ralph start), not on
      cold launch. Handle "denied" gracefully (in-app banner: notifications
      off, tap to enable).
- [ ] Flutter tests: a test that sign-in triggers token registration
      (mock the service), a test that opening a conversation subscribes its
      topic, a permission-denied-path widget test.

**Unify ralph loop pushes through the server dispatcher:**

- [ ] Add `server/push/ralph_events.py` (overlay): thin adapter that maps
      the three ralph loop-level events to `PushDispatcher.send_for_event`
      using NEW canonical kinds the Flutter decoder learns this phase:
      `ralph_question`, `ralph_halted`, `ralph_completed` (plus reuse
      `ralph_advanced` for queue-advance). It resolves the loop's owning
      `user_id` (from the loop's stored JWT `sub` / `RALPH_OH_JWT`) and the
      associated `conversation_id` (= ralph `project_id`) so the push
      deep-links via `oh://conversations/<id>` (NOT `pockethands://`).
      Best-effort, never breaks the loop.
- [ ] Add a JWT-gated overlay endpoint `POST /api/v1/ralph/notify` (perm
      `ralph:read` or new `ralph:notify`) body `{event, project_id, detail}`
      that invokes `ralph_events` → `PushDispatcher`. Keeps credentials
      server-side and reuses the per-user `device_tokens` table (NO
      separate `devices.json`).
- [ ] Invoke `/api/v1/ralph/notify` from the ralph scripts at the three
      moments (with `RALPH_OH_JWT`):
      - **question/halt** — in `.cursor/skills/ralph/scripts/_loop_inner.sh`
        where it writes `.ralph/questions/pending/` (RALPH_QUESTION) and on
        `RALPH_BLOCKED` / 3× `RALPH_ITER_FAIL` (existing escalation points,
        §1.2) → `event=ralph_question` / `ralph_halted`.
      - **completion** — at clean loop end (all boxes checked / SUMMARY.md
        exit path) → `event=ralph_completed`.
      - **queue advance/complete** — at the queue auto-advance point. NOTE:
        the `ralph_archive_and_advance.sh` script referenced by
        `ralph_push.py` does NOT exist in `.cursor/skills/ralph/scripts/` —
        find the REAL advance call site (supervisor or `_loop_inner.sh`)
        and hook `/ralph/notify` there.
- [ ] Deprecate `server/services/ralph_push.py`'s standalone CLI + its
      separate `devices.json` registry in favour of the unified path. Keep
      the payload-builder functions if reused, but route sends through
      `PushDispatcher`. Add a comment marking the old CLI superseded. (The
      APNs placeholder stays untouched — iOS is later.)
- [ ] Flutter decoder: extend `firebase_push_notification_service.dart`
      `decodeRemoteMessage()` + the deep-link router to accept the new
      `ralph_*` kinds and route them (`ralph_question` → open conversation +
      pending-question card / dashboard; `ralph_halted` → dashboard;
      `ralph_completed` → conversation). Keep the existing
      `finished`/`error`/`awaiting_input` handling unchanged.
- [ ] Tests: server test that each ralph event → exactly one
      `send_for_event` with the right kind + `oh://conversations/<id>`
      deep-link via the unified dispatcher (FCM mocked); isolation test
      (loop A's notify never sends to user B's tokens); Flutter decoder
      test for the new `ralph_*` kinds.
- [ ] **Gate 7 acceptance**: signing in registers a device token on the
      live server; opening a conversation subscribes its topic; a ralph
      loop hitting a question / halt / completion each fire exactly one
      push through the SAME dispatcher to the SAME per-user token set with
      an `oh://conversations/<id>` deep-link; the old `ralph_push` CLI is
      no longer the live path; tests green.

---

### Phase 8 — End-to-end Android verification + deploy doc

> Code-green is not enough — the human's requirement is "full
> notifications WORKING on Android". This phase produces the deploy steps
> + a self-test surface so a real push lands on a real phone, and
> documents the one human-only step (drop the Firebase service-account
> JSON on WSL).

- [ ] Update `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` (exists) so it
      reflects the `app_server/app.py` wiring (NOT the dead `server/app.py`
      shim), the unified ralph push path, and the env vars
      (`POCKETHANDS_FCM_ENABLED`, `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`,
      `POCKETHANDS_FCM_DB_PATH`). Reference the rebuild flow per
      `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5.
- [ ] Add a read-only host-diagnostics command `fcm_status` to
      `server/host_diagnostics/dispatch.py` (per AGENTS.md "Host
      diagnostics"): reports service-account JSON present?, `is_registered()`
      / `registered_via()`, device-token count for the calling user, and
      `fcm_enabled` — so the human can verify wiring from the app.
- [ ] Add a "Send test notification" button in Flutter app settings (calls
      `POST /api/v1/push/device-tokens/test`) so the user can confirm
      end-to-end delivery from the phone with one tap.
- [ ] Write `docs/POCKETHANDS_NOTIFICATIONS_E2E.md` (a /docs summary per
      the project-docs rule): the full event matrix (chat finished/error/
      awaiting_input + ralph question/halt/completed/advanced), which
      transport each uses (now ALL one dispatcher), deep-link routing, and
      per-user isolation guarantees. Android supported; iOS/APNs explicitly
      out-of-scope (placeholder).
- [ ] Verification checklist (manual, for the human after rebuild +
      service-account JSON drop): (1) sign in → token registered (via
      `fcm_status`); (2) tap "Send test notification" → push within 5s;
      (3) normal chat task finishes → push arrives; (4) Ralph loop in Ralph
      mode hits an in-loop question (async mode) → `ralph_question` push
      arrives + tapping opens the dashboard question card; (5) Ralph loop
      completes → `ralph_completed` push. Each is a runbook checkbox.
- [ ] **Gate 8 acceptance**: the deployment runbook + E2E doc are written
      and internally consistent with the `app_server` wiring; `fcm_status`
      returns the wiring state; the in-app test button calls the test
      endpoint; the manual verification checklist is complete and ready for
      the human's one-time service-account JSON drop. (Actual on-device
      delivery is the human's post-merge step — it needs the Firebase JSON
      on WSL — but EVERYTHING not requiring that JSON must be green.)

---

## 7. What this addendum deliberately does NOT do

- **iOS / APNs**: out of scope. Android only (the human's "working on
  Android today" requirement). The APNs placeholder in `ralph_push.py`
  stays a placeholder; a future PRD wires APNs post-Apple-enrollment.
- **Web push**: out of scope (`DefaultFirebaseOptions` throws on web).
- **The Firebase service-account JSON**: produced/dropped by the human
  (one-time, per FCM_SERVER_PLAN §6 + the deployment runbook). All CODE
  that uses it is in scope; the secret itself is never committed.
- **Re-architecting the supervisor**: Phases 5/7 hook the EXISTING
  escalation + advance points; they do not rebuild the 0..N-loop manager.

---

## 8. Hardening notes (Sentinel-reviewed 2026-05-31)

These are NON-OPTIONAL constraints surfaced by a Sentinel review of this
addendum; the tracker tasks above were annotated inline with the matching
finding ids. Restated here so the implementing loop can't miss them:

- **Authz on every new endpoint (highest priority).**
  `POST /api/v1/ralph/notify` MUST verify the JWT `sub` OWNS the supplied
  `project_id`/`conversation_id` (cross-check the supervisor's
  user→loop registry) and 403 on mismatch — otherwise an authenticated
  caller could spoof `ralph_question`/`ralph_halted`/`ralph_completed`
  pushes for arbitrary or cross-user projects. `POST /api/v1/presence/
  heartbeat` MUST bind presence to `get_user_id()` (the sub) and never
  trust a body-supplied user/conversation id. `POST /api/v1/oracle/
  {predict,record}` already derive `user_id` from sub ONLY — keep it that
  way. Each gets an A-vs-B isolation test.
- **"Enabled-but-dark" is a FAILURE, not a healthy state.** The missing-
  service-account-JSON degrade-to-noop exists only for boot-safety. When
  `POCKETHANDS_FCM_ENABLED=1` AND the JSON is absent/invalid, `fcm_status`
  MUST report a clear failure and the dispatcher MUST log a once-per-
  process warning. Given the requirement is "push working today", a green
  acceptance path that silently delivers nothing is the exact trap to avoid.
- **Per-event delivery observability.** Every push attempt on the user-
  blocking paths (chat finished/error/awaiting_input AND ralph question/
  halt/completed) logs a structured line: kind, resolved user/conversation,
  token-lookup count, send attempted, FCM success/failure + status code,
  degraded/no-op reason. The dispatcher already retries 5xx (3×, exp
  backoff) — surface the FINAL per-token outcome, never swallow it.
- **Escalation audit trail.** Phase 5 logs each routing decision
  (round_id, mode, chosen branch, presence state) so a dropped/misrouted
  in-loop question is diagnosable — that's the failure mode Phase 5 exists
  to prevent.
- **Commit discipline (workflow, per AGENTS.md rule 5/6).** These addendum
  phases drive the autonomous loop; any uncommitted tracker/PRD addition is
  at risk from Ralph's stash/pop + branch-advance. Persist promptly.

---
