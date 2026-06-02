<!--
  GoCode — Unified Chat + Autopilot (Ralph rename) PRD
  Author: human + Cursor (context-gathering session 2026-06-02)
  Runner: intended for a claude-tmux Ralph loop on the Mac.
  Scope: Flutter app (pockethands/) display-strings + composer routing,
         PLUS one small server overlay endpoint (POST /api/v1/ralph/classify).
  Wire identifiers (/api/v1/ralph/*, runner kinds, storage keys) stay `ralph`.
  Only USER-FACING strings change to "Autopilot".
-->

# GoCode — Unified Chat + Autopilot (Ralph Rename) PRD

**Date:** 2026-06-02
**Status:** planned
**Scope:** `pockethands/` Flutter client (primary) + ONE additive server overlay endpoint
**Brand precedent:** mirrors `GOCODE_REBRAND_PRD_2026-05-30.md` — rename **display strings only**, leave every wire-level identifier byte-for-byte unchanged.

---

## 0. TL;DR

Today the chat composer has a manual **Agent ⇄ Ralph** `SegmentedButton` toggle. The user
picks the mode by hand; "Ralph" means nothing to non-coders; and a small task can be
accidentally fired as an autonomous loop (or a big task accidentally run as a single turn).

This PRD does three things, with **zero feature loss**:

1. **Remove the Agent/Ralph toggle entirely.** There is now **one chat**. It defaults to
   normal turn-by-turn agent behaviour (because most tasks are small).
2. **Auto-route on send (hybrid).** A cheap heuristic + a fast LLM classification turn
   decides whether the request is a *small task* (→ normal agent turn) or a *long/big job*
   (→ autonomous loop). **Very-high-confidence** big jobs auto-fire the loop; **borderline**
   ones surface a one-tap suggestion chip ("This looks like a bigger job — Run on Autopilot? /
   Just chat"). Small/ambiguous-short tasks always stay in normal chat. A user can ALWAYS
   force a loop manually (button + `/autopilot` command) so loops never "fail to trigger
   when wanted".
3. **Rename "Ralph" → "Autopilot"** everywhere user-facing (Settings, queue screen, status
   pill, composer chip, empty-state copy, slash command). Wire stays `ralph`.

All existing Autopilot (Ralph) features are preserved exactly: the PRD synthesis, the
autonomous loop, the **queue screen with reorder + per-entry ETAs**, the **status pill with
`+N queued` badge + ETA-to-finish**, the composer status strip, the PRD sheet, the 5
Autopilot screens, the Oracle-Prime rescue, and all slash commands. Only the *entry point*
changes (auto-route + suggestion chip + manual button) and the *name* (Autopilot).

---

## 1. Background — current architecture (verified 2026-06-02)

### 1.1 Mode selection (to be removed)
- `pockethands/lib/features/conversations/composer_mode.dart` — `enum ComposerMode { agent, ralph }`,
  default `agent`, persisted device-locally per conversation (`shared_preferences` key
  `composer_mode.mode:<conversationId>`). Frame-0 pre-warm cache so a cold-launched Ralph
  chat renders orange on frame 0.
- `pockethands/lib/features/conversations/composer_mode_toggle.dart` — the `SegmentedButton`
  widget (`kComposerModeToggleKey`), mounted in the AppBar of `chat_screen.dart`.

### 1.2 Send branching (to be replaced by auto-route)
- `chat_screen.dart` `_send()` (~line 1432): parses `/ralph*` slash commands first, then reads
  the per-conversation `ComposerMode` and branches:
  - `agent` → `_sendAgentTurn()` → `SendMessageService` (`/app-conversations/{id}/send-message`,
    or `/conversations/{id}/pending-messages` when the agent is busy; local cap 10).
  - `ralph` → `_sendRalphMode()` → `RalphApi.synthesize` → `POST /api/v1/ralph/synthesize`
    (message → PRD → auto-start loop). Shows an optimistic bubble + "Drafting a plan…" +
    a "Plan ready" snackbar with a "View PRD" action.

### 1.3 The synthesize endpoint (reused as-is)
- `POST /api/v1/ralph/synthesize` (`.pockethands-patches/v0/openhands/server/routes/ralph.py:681`)
  already turns a plain message into a checkbox PRD (LLM via `ralph_synthesis.py`, deterministic
  fallback) **and auto-starts the loop**. The new classifier does NOT replace this — it only
  decides *whether* to call it. When we route to a loop, we call `synthesize` exactly like
  `_sendRalphMode` does today.

### 1.4 Ralph theming + features (preserved, renamed only)
- `ralph_theme.dart` (orange chrome), `chat_ralph_status_pill.dart` (status pill + ETA formulas
  `chatRalphEtaToFinish` / `chatRalphEtaToStart` / `chatRalphAvgSecondsPerPrd`),
  `ralph_composer_status_strip.dart`, `ralph_queue_screen.dart` (reorder + per-entry ETAs),
  `ralph_status_tile.dart` (`+N queued` badge), `ralph_prd_sheet.dart`, the 5 Autopilot screens
  (`ralph_dashboard_screen.dart`, `ralph_progress_screen.dart`, `ralph_stream_screen.dart`,
  `ralph_archives_screen.dart`, `ralph_queue_screen.dart`).
- Slash commands: `slash_command_handler.dart` (`SlashCommandParser`, tokens `ralph`,
  `ralph-status`, `ralph-queue*`, etc.).

### 1.5 Brand precedent
- The app already rebranded **PocketHands → GoCode** as a *display-string-only* pass
  (`GOCODE_REBRAND_SUMMARY.md`). This PRD applies the SAME discipline to "Ralph → Autopilot":
  user-visible text changes; wire identifiers, endpoints, storage keys, runner kinds, and
  file names stay `ralph`.

---

## 2. Goals & non-goals

### Goals
- **G1.** One chat. No Agent/Ralph toggle. Default = normal agent turn.
- **G2.** Auto-route each send: small → agent turn; big → Autopilot loop. Hybrid confidence:
  auto-fire only on very-high confidence, else suggest with a one-tap chip.
- **G3.** Never lose a feature. Every Autopilot capability remains reachable.
- **G4.** Always allow a manual loop (button + `/autopilot`/`/auto` command) — loops must never
  be impossible to trigger when the user wants one.
- **G5.** Never hijack a small task into a loop without an explicit confirm (auto-fire only on
  very-high confidence; everything below is suggest-then-confirm).
- **G6.** Rename "Ralph" → "Autopilot" in ALL user-facing strings. Wire stays `ralph`.

### Non-goals
- **NG1.** No rename of `/api/v1/ralph/*`, runner kinds, `shared_preferences` keys, Dart file
  names, class names, or provider names. (Internal `ralph` identifiers are invisible to users
  and risky to rename — out of scope.)
- **NG2.** No change to the autonomous loop engine, the supervisor, the queue state machine, or
  the ETA formulas.
- **NG3.** No change to GitHub OAuth, isolation, or MCP wiring.

---

## 3. The auto-routing design (hybrid)

The router decides, **on send**, between three outcomes:

| Outcome | When | Effect |
|---|---|---|
| `agent` | Default. Small/short/question/single-file/most tasks. | Normal agent turn (today's `_sendAgentTurn`). |
| `autopilot_auto` | **Very-high-confidence** big job. | Auto-fire the loop (today's `_sendRalphMode` path) with a non-blocking "Building this on Autopilot — [Undo]" snackbar. |
| `autopilot_suggest` | Borderline / medium-confidence big job. | Send the normal agent turn is NOT done yet — instead show an inline suggestion chip; user taps **Run on Autopilot** or **Just chat**. |

### 3.1 Two-stage classification (cheap → smart)

**Stage 1 — local heuristic (no network, instant).** Runs first in Dart. Produces a
`provisionalRoute` + `provisionalConfidence` and can SHORT-CIRCUIT the LLM call:

- **Hard agent (skip LLM, route `agent`):**
  - message is a `/ralph*` / `/autopilot*` / `/auto*` slash command (already handled before routing),
  - message length < 12 words AND no big-job keyword,
  - message is clearly a question (starts with who/what/why/how/where/when/can/does/is/should, or ends with `?`) AND < 25 words,
  - message references a single file/symbol edit ("rename X", "fix the typo in Y", "add a comment").
- **Strong autopilot signal (still confirm via LLM unless very strong):** presence of any
  big-job keyword/phrase, e.g.: `overnight`, `autonomous`, `keep going until`, `loop`,
  `build the (whole|entire|full)`, `implement (all|every|the entire)`, `migrate the (whole|entire)`,
  `refactor the (whole|entire|codebase)`, `end to end`, `e2e`, `test (every|all) (screen|page|flow)`,
  `marionette`, `playwright`, `qa sweep`, `full test`, `until it (works|passes|builds)`,
  `over the next (hour|few hours|night)`, multi-item checklists (≥3 lines starting `-`/`*`/`1.`).
- Anything else → **defer to Stage 2**.

> Note on testing tasks: the user explicitly called out that "test on marionette/playwright"
> and similar QA sweeps are *usually* Autopilot. Those keywords are strong signals, but they
> still pass through Stage 2 so a tiny "run the existing playwright test once" doesn't get
> over-escalated. Stage 2's job is to catch that nuance.

**Stage 2 — LLM classification turn (fast, server-side, cached model).** A NEW additive
endpoint `POST /api/v1/ralph/classify` runs a single, tightly-bounded LLM turn using the
caller's active LLM profile (reusing the exact guarded seam machinery in `ralph_synthesis.py`)
and returns strict JSON:

```json
{ "route": "agent" | "autopilot", "confidence": 0.0-1.0, "reason": "<= 12 words" }
```

- Hard wall-clock cap (default 12s, env `POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC`). On timeout,
  model error, or no-upstream → **degrade to the Stage-1 provisional** (fail safe: default `agent`
  unless Stage 1 found a strong autopilot signal, in which case `autopilot_suggest`). Classification
  NEVER blocks the user: while it runs we show a subtle inline spinner on the send affordance
  (max the timeout), then resolve.

### 3.2 Confidence → outcome mapping (the "hybrid" thresholds)

Let `c` be the final confidence for **autopilot** (heuristic-strong cases may pin `c` high
without the LLM; otherwise `c` comes from Stage 2):

- `route == agent` (from LLM or heuristic) → **`agent`**. Always. No chip.
- `route == autopilot` AND `c >= 0.90` → **`autopilot_auto`** (auto-fire + Undo snackbar).
- `route == autopilot` AND `0.60 <= c < 0.90` → **`autopilot_suggest`** (chip).
- `route == autopilot` AND `c < 0.60` → **`agent`** (too weak to even suggest; just chat).

Thresholds are CONSTANTS in one Dart file (`autopilot_routing.dart`) so they can be tuned in
one place. Defaults above. Document them inline.

### 3.3 The Undo guarantee (anti-hijack for auto-fire)

When `autopilot_auto` fires, we DO start the loop immediately (so the magical case is fast),
but we show a persistent snackbar: **"Building this on Autopilot — Undo"** for ~8s. Tapping
**Undo** calls `POST /api/v1/ralph/stop` (force) for that conversation and restores the message
into the composer so the user can resend as a plain chat. This makes even the auto-fire path
recoverable in one tap → satisfies G5 without sacrificing G2's magic.

### 3.4 The suggestion chip (the borderline case)

Rendered inline above the composer (NOT a modal — non-blocking). Copy:

> ⚡ **Looks like a bigger job.** Run it on Autopilot so it keeps working until it's done?
> **[ Run on Autopilot ]**  **[ Just chat ]**
> _<reason from classifier, e.g. "multi-step build across several files">_

- **Run on Autopilot** → `_startAutopilot()` (the synthesize path).
- **Just chat** → `_sendAgentTurn()` with the original message; chip dismisses; the choice is
  remembered for the rest of this conversation as a soft bias toward `agent` (so we stop nagging).
- The chip auto-dismisses if the user edits/sends something else.

### 3.5 Manual override (G4 — loops always reachable)

Two always-on manual paths, independent of the classifier:

1. **Visible affordance.** A small **"Run on Autopilot"** action in the composer overflow
   (the `+`/attach menu or a long-press on the send button). Always available, even for a
   one-word task. Bypasses the classifier and goes straight to `_startAutopilot()`.
2. **Slash command.** `/autopilot <text>` and `/auto <text>` start a loop directly (route to the
   same synthesize/start path the old `/ralph <text>` used). See §5 for the command rename.

---

## 4. Server: `POST /api/v1/ralph/classify` (NEW, additive)

> **WSL-only rule reminder:** backend Python is edited on the WSL server, NOT the Mac. The
> Mac repo carries the overlay under `.pockethands-patches/v0/...` and the rebuild flow in the
> deploy runbook §2.5 ships it. This PRD's Dart work is Mac-side; the one Python file is an
> **overlay edit** committed to `.pockethands-patches/v0/openhands/server/routes/ralph.py`
> (+ a tiny helper in `ralph_synthesis.py`). The loop that runs this PRD on the Mac will edit
> the overlay copy and the human will trigger the WSL rebuild — DO NOT ssh-edit live files.

### 4.1 Contract
- **Route:** `POST /api/v1/ralph/classify`, auth `ralph:start` permission (same as synthesize).
- **Body:** `{ "message": str, "conversation_id": str, "selected_repository": str | null }`.
- **200 response:**
  ```json
  { "route": "agent" | "autopilot", "confidence": 0.0, "reason": "string", "source": "llm" | "fallback" }
  ```
- **Errors:** `422 empty_message` (mirrors synthesize). NEVER 5xx for a model failure — degrade
  to `{route:"agent", confidence:0.0, reason:"classifier unavailable", source:"fallback"}`.

### 4.2 Implementation seam (reuse, don't reinvent)
- Add `classify_task_route()` to `ralph_synthesis.py` alongside `synthesize_prd_markdown()`,
  using the SAME guarded-import pattern (FileSettingsStore + LLM, all inside try/except, any
  failure → `None`). It runs one `llm.completion()` off-thread under
  `POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC` (default 12.0, floor 1.0).
- Add a co-located prompt asset `ralph_classify_prompt.md` (next to `ralph_synthesis_prompt.md`)
  with an inline `_FALLBACK_CLASSIFY_PROMPT`. The prompt instructs the model to return STRICT
  JSON only, defines "big job" vs "small task", and gives few-shot examples (incl. the
  marionette/playwright nuance: a *full* QA sweep = autopilot; running *one* existing test =
  agent).
- The route parses the model's JSON defensively (strip code fences, `json.loads`, clamp
  `confidence` to [0,1], coerce unknown `route` → `agent`). Bad/unparseable → fallback.
- Add an `info` log on the fallback path (mirrors the synthesize observability pattern) so a
  broken user LLM profile is visible.

### 4.3 Why a server endpoint (not client-only heuristics)
The Stage-1 heuristics live in Dart and handle the obvious cases for free. The LLM stage MUST
be server-side because the LLM profile + credentials live server-side (per-user isolation) —
the app never holds the model key. This matches `synthesize` exactly.

---

## 5. Rename: "Ralph" → "Autopilot" (display strings only)

**Rule:** change only strings a user can read. Leave every identifier (`ralph`, `Ralph` in
class/var/file names, `/api/v1/ralph/*`, runner kinds, prefs keys) untouched. This is the same
discipline that made the GoCode rebrand safe.

### 5.1 Slash command rename (user-facing token only)
In `slash_command_handler.dart`:
- Add `autopilot`, `auto` tokens as **aliases** mapping to `SlashCommandKind.start`
  (same as `ralph` → start). Add `autopilot-status`, `autopilot-queue`, `autopilot-stop`,
  `autopilot-progress`, `autopilot-stream`, etc. aliases for each existing `ralph-*` token.
- **Keep all `ralph*` tokens** as hidden back-compat aliases (parse identically, never advertised
  in help/UI). This protects muscle-memory, existing notifications, and docs.
- The `command` field on `ParsedSlashCommand` keeps the typed token (so we know which alias was
  used) but **all user-facing help/hint text uses `/autopilot`**.
- Any in-app "type `/ralph …`" hint strings → "type `/autopilot …`".

### 5.2 String-map (apply each; LEFT is current user-facing text, RIGHT is new)
This is the authoritative rename list. Search each file for the LEFT string and replace the
**display text** only (NOT identifiers). Where a string is built from `composerModeLabel` etc.,
update the function's returned string, not the enum case.

| Where (file) | Current display text | New display text |
|---|---|---|
| `composer_mode_toggle.dart` `composerModeLabel` | `"Ralph"` | `"Autopilot"` (this toggle is being removed, but if any label survives, rename) |
| `composer_mode_toggle.dart` `composerModeDescription` | `"Ralph mode: turn a request into a plan and run it autonomously"` | `"Autopilot: turn a request into a plan and run it until it's done"` |
| `chat_ralph_status_pill.dart` | collapsed pill `"Ralph NN%"` | `"Autopilot NN%"` |
| `chat_ralph_status_pill.dart` expanded sheet | `"Manage queue →"`, "Stop loop", any "Ralph" header | header → "Autopilot", keep "Stop", "Manage queue →" |
| `ralph_queue_screen.dart` | screen title / "Ralph queue" / "Next up after current loop" | "Autopilot queue" / keep "Next up…" |
| `ralph_status_tile.dart` | any "Ralph" label, `+N queued` badge tooltip | "Autopilot" |
| `ralph_composer_status_strip.dart` | any "Ralph" label | "Autopilot" |
| `ralph_prd_sheet.dart` | "Ralph PRD" / "Plan" headers | "Autopilot plan" / "Plan" |
| `chat_screen.dart` `_ChatEmpty` (Ralph empty-state) | Ralph empty copy + icon caption | "Autopilot" copy |
| `chat_screen.dart` snackbars | "Plan ready — building it autonomously now." | keep (no "Ralph"); ensure any "Ralph" text → "Autopilot" |
| `home_screen.dart` / `home_body.dart` | any "Ralph" tile titles/subtitles | "Autopilot" |
| `llm_profiles_screen.dart` | `"Default Ralph Wiggums Loop Model"` setting label + help | `"Default Autopilot Model"` + updated help text |
| `settings_service.dart` | any user-facing "Ralph" copy (NOT the storage key) | "Autopilot" |
| `connect_agent_screen.dart` / `connected_agents_screen.dart` | any "Ralph" user copy | "Autopilot" |
| `project_detail_screen.dart` | any "Ralph" user copy | "Autopilot" |
| `ralph_dashboard_screen.dart` / `ralph_progress_screen.dart` / `ralph_stream_screen.dart` / `ralph_archives_screen.dart` | titles/headers "Ralph …" | "Autopilot …" |
| any "View PRD" / drafting copy | (no "Ralph") | keep |

> **CRITICAL for the loop:** Before replacing, run `rg -n "Ralph" pockethands/lib` and review
> EACH hit. Replace **display strings** (anything inside a user-visible `Text(...)`, tooltip,
> `label:`, `title:`, snackbar, semantics label, help text). **DO NOT** replace: class names,
> file names, provider names, variable names, comments referencing the engine, enum cases
> (`ComposerMode.ralph`), prefs keys, or `/api/v1/ralph` paths. When unsure whether a hit is
> user-facing, leave it and note it in the tracker.

---

## 6. Flutter implementation plan

### 6.1 New files
- `pockethands/lib/features/conversations/autopilot_routing.dart` — pure routing logic:
  - `enum AutopilotRoute { agent, autopilotAuto, autopilotSuggest }`
  - `class AutopilotRoutingThresholds` — the constants from §3.2 (`autoFire = 0.90`,
    `suggestFloor = 0.60`).
  - `AutopilotHeuristicResult classifyHeuristically(String message)` — pure Stage-1 (§3.1).
    Returns `{ provisionalRoute, confidence, strong: bool, skipLlm: bool, reason }`.
  - `AutopilotRoute resolveRoute({required String llmRoute, required double confidence, required AutopilotHeuristicResult heuristic})` — pure §3.2 mapping. Fully unit-testable, no Flutter/network.
  - Keep ALL big-job keyword lists here as `const` so they're tunable in one place.
- `pockethands/lib/services/autopilot_classifier_api.dart` — typed client for
  `POST /api/v1/ralph/classify`. Method `classify({baseUrl, message, conversationId, selectedRepository})`
  → `AutopilotClassification { route, confidence, reason, source }`. On any network/parse error
  returns a `fallback` classification (route `agent`, confidence 0). 12s client timeout matching
  the server cap. (May live inside `ralph_api.dart` instead — implementer's choice; keep it typed.)
- `pockethands/lib/features/conversations/autopilot_suggestion_chip.dart` — the §3.4 inline chip
  widget. Stateless; takes `reason`, `onRunAutopilot`, `onJustChat`. Stable key
  `ValueKey('autopilot-suggestion-chip')`.

### 6.2 Edits to `chat_screen.dart`
- **Remove** the `ComposerModeToggle` from the AppBar actions. Remove the `isRalph`-driven
  `Theme(...)` wrap of the whole Scaffold IF we drop per-conversation orange chrome for normal
  chat. **Decision:** keep the orange Autopilot chrome ONLY while a loop is *active* for this
  conversation (drive it off Autopilot status, not off the removed toggle). See §6.4.
- Rework `_send()`:
  1. Parse slash commands first (unchanged; now also matches `/autopilot`, `/auto`).
  2. Run `classifyHeuristically(message)`.
     - If `heuristic.skipLlm` → use heuristic route directly.
     - Else call `autopilotClassifierApi.classify(...)` (show subtle send-spinner up to timeout),
       then `resolveRoute(...)`.
  3. Switch on the resolved `AutopilotRoute`:
     - `agent` → `_sendAgentTurn()` (unchanged).
     - `autopilotAuto` → `_startAutopilot()` + show the Undo snackbar (§3.3).
     - `autopilotSuggest` → set `_pendingSuggestion = SuggestionState(message, reason)`; render
       the chip; **do not send yet**. The user's tap resolves it.
- Add `_startAutopilot()` = today's `_sendRalphMode()` body (synthesize path), renamed and reused
  verbatim. Keep `_sendRalphMode` as a thin alias or rename call-sites — do NOT duplicate logic.
- Add the "Run on Autopilot" manual action to the composer overflow / send long-press (§3.5).
- The "Just chat" tap on the chip records a per-conversation soft bias (in-memory or reuse the
  existing `composer_mode` store's space — but DO NOT resurrect the toggle UI) so we stop
  suggesting for the rest of the session.

### 6.3 Delete / retire
- `composer_mode_toggle.dart` — **delete** (widget no longer mounted). Remove its tests.
- `composer_mode.dart` — **keep the store** (it's harmless and the "Just chat" soft-bias may
  reuse it), but the toggle/segmented UI is gone. If nothing references `ComposerModeController`
  after the rework, delete it too and its tests. Implementer decides based on final wiring;
  whichever path, leave NO dead `import` and NO unused provider.
- Any test that asserts the toggle exists (`kComposerModeToggleKey`) → delete or rewrite to
  assert the toggle is ABSENT and the chip/auto-route behaves correctly.

### 6.4 Orange Autopilot chrome (preserve, re-trigger)
Today the orange theme keys off `isRalph` (the removed toggle). Re-key it off **"is an Autopilot
loop active for this conversation?"** — i.e. the Autopilot status pill already polls
`/ralph/status`; when a loop is active for this conversation, apply `ralphChatTheme(...)`. This
keeps the visual identity for live loops without a manual toggle. The status pill + composer
status strip already render only when a loop exists, so this is a small condition change.

---

## 7. Tasks

> Ordered so each task is independently verifiable (implement → test → verify). The loop should
> check a box only when that task's verification passes. Dart tasks are Mac-side; the one
> Python task is an **overlay edit** (`.pockethands-patches/v0/...`) — do NOT touch live WSL files.

### Phase 1 — Pure routing logic (no UI yet)
- [ ] Create `pockethands/lib/features/conversations/autopilot_routing.dart` with `AutopilotRoute`, `AutopilotRoutingThresholds` (autoFire 0.90, suggestFloor 0.60), `AutopilotHeuristicResult`, `classifyHeuristically(message)` (§3.1), and `resolveRoute(...)` (§3.2). No Flutter/network imports.
- [ ] Add `test/features/conversations/autopilot_routing_test.dart` covering: hard-agent short messages, questions, single-file edits, strong-autopilot keywords (overnight/e2e/marionette/playwright/build-the-whole), multi-item checklists, and every confidence→outcome boundary (0.59, 0.60, 0.89, 0.90). All pass with `flutter test`.

### Phase 2 — Server classify endpoint (overlay)
- [ ] Add `classify_task_route()` + `ralph_classify_prompt.md` asset + `_FALLBACK_CLASSIFY_PROMPT` to `.pockethands-patches/v0/openhands/server/routes/ralph_synthesis.py`, mirroring `synthesize_prd_markdown()` (guarded imports, off-thread `llm.completion()`, `POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC` default 12.0 floor 1.0, returns `None` on any failure).
- [ ] Add `POST /api/v1/ralph/classify` to `.pockethands-patches/v0/openhands/server/routes/ralph.py` (auth `ralph:start`, body `{message, conversation_id, selected_repository?}`, defensive JSON parse + clamp, `422 empty_message`, fallback `{route:"agent",confidence:0,source:"fallback"}` on any model failure, info-log on fallback). NEVER 5xx for model errors.
- [ ] Add a Python unit test (overlay test dir) for the classify route: empty message → 422; model-unavailable → fallback agent; well-formed model JSON → passthrough; malformed model JSON → fallback. Document the WSL rebuild step in the tracker note (human triggers rebuild per runbook §2.5).

### Phase 3 — Client classifier + send rework
- [ ] Add typed classifier client `classify(...)` (in `autopilot_classifier_api.dart` or `ralph_api.dart`) → `AutopilotClassification`, with a 12s timeout and a safe `fallback` (route agent) on any error. Unit-test the JSON parse + error→fallback path.
- [ ] Rework `chat_screen.dart` `_send()` to: parse slash commands → `classifyHeuristically` → (conditionally) `classify()` → `resolveRoute` → branch to `_sendAgentTurn` / `_startAutopilot` (+Undo) / show suggestion chip. Keep `_sendRalphMode` logic intact (rename to `_startAutopilot`, no duplication). `flutter analyze` clean.

### Phase 4 — Suggestion chip + Undo + manual override
- [ ] Create `autopilot_suggestion_chip.dart` (§3.4) and mount it above the composer when `_pendingSuggestion != null`. "Run on Autopilot" → `_startAutopilot`; "Just chat" → `_sendAgentTurn` + per-conversation soft-bias so it stops suggesting.
- [ ] Implement the auto-fire Undo snackbar (§3.3): "Building this on Autopilot — Undo" (~8s); Undo calls `RalphApi.stop(force)` for the conversation and restores the message to the composer.
- [ ] Add the always-on manual "Run on Autopilot" action (composer overflow menu AND/OR send-button long-press, §3.5). Bypasses the classifier. Add a widget test asserting it triggers `_startAutopilot`.

### Phase 5 — Remove the toggle
- [ ] Remove `ComposerModeToggle` from `chat_screen.dart` AppBar; delete `composer_mode_toggle.dart` and its tests. Re-key the orange Autopilot chrome off "loop active for this conversation" (§6.4), not the removed toggle.
- [ ] Decide `composer_mode.dart`'s fate (keep store for soft-bias OR delete if unreferenced); ensure NO dead imports / unused providers. `flutter analyze` clean; rewrite/delete the toggle widget tests so the suite passes.

### Phase 6 — Slash command rename
- [ ] In `slash_command_handler.dart`: add `/autopilot` + `/auto` (+ `autopilot-status`, `autopilot-queue*`, `autopilot-stop`, `autopilot-progress`, `autopilot-stream` aliases) mapping to the same `SlashCommandKind`s; KEEP all `ralph*` tokens as hidden back-compat aliases. Update all user-facing help/hint strings to `/autopilot`.
- [ ] Add/extend `slash_command_handler` tests: `/autopilot <text>` and `/auto <text>` parse to `start`; `/ralph <text>` still parses to `start` (back-compat); the longest-first ordering still resolves `/autopilot-queue-add` correctly.

### Phase 7 — The "Ralph → Autopilot" string rename
- [ ] Run `rg -n "Ralph" pockethands/lib` and rename ONLY user-facing display strings per the §5.2 table (status pill "Autopilot NN%", queue screen "Autopilot queue", LLM profile "Default Autopilot Model", empty-state, snackbars, home tiles, the 5 screens' titles). Do NOT touch identifiers/files/keys/endpoints/enum cases/comments.
- [ ] `rg -n "\"Ralph|'Ralph| Ralph |>Ralph" pockethands/lib` (display-ish hits) returns no user-facing "Ralph" left; `flutter analyze` clean; `flutter test` green; visually confirm Settings shows "Default Autopilot Model".

### Phase 9 — Git bar + Review/Merge/Push (§11)
- [ ] Add the 6 `/api/v1/git/*` endpoints (§11.7) as an additive overlay router in `.pockethands-patches/v0/openhands/server/routes/` (new `git_ops.py`): `pull` (rebase --autostash), `push` (FF-only, never force), `diff`, `merge` (source→target + push), `pull-request` (push + open GitHub/GitLab PR via the user's linked OAuth token), `branches/search`. Branch guard + structured `{reason,detail}` errors. Mount on the app factory. Pytest with a fake git runner + temp repo + isolation test. (Human triggers WSL rebuild per runbook §2.5.)
- [ ] Add typed client `pockethands/lib/services/git_ops_api.dart` for the 6 endpoints, each with a safe error path mapped to a user message. Unit-test JSON parse + error mapping.
- [ ] Add `pockethands/lib/features/conversations/git_bar.dart` (key `chat-git-bar`): Pull + Push always; "Review & Merge" only when the conversation has a mergeable `ralph/*` Autopilot branch; collapses while the composer is focused/non-empty, expands when idle. Widget test: collapse-on-typing, Review&Merge visibility gating, muted state with no repo.
- [ ] Add `pockethands/lib/features/conversations/review_merge_sheet.dart`: header + commit count + changed-files summary (`/git/diff`) + target-branch picker (default pre-selected from PRD C / repo default, remembers on change, §11.5) + side-by-side **Merge & push** (default) and **Create PR** (secondary) actions wired to `/git/merge` and `/git/pull-request`. Widget test both actions + branch retarget + remember-on-change.
- [ ] Wire `chat_screen.dart`: mount the git bar; read `git_publish.mode` + default branch + `git_publish.auto_on_finish` from settings (PRD C if present, else fallbacks per §11); implement auto-publish-on-finish (§11.6) that fires Merge&push or Create PR when the loop finishes IF `auto_on_finish` is ON, respects branch guard + pull-before-push safety, and sends a phone notification on success/failure. Widget/integration test: auto-publish OFF (explicit affordance shown) vs ON (publishes + notifies); failure → explicit affordance + error notification.

### Phase 8 — Final gate
- [ ] Full `flutter analyze` clean + `flutter test` green across the whole `pockethands/` suite. No dead code, no unused imports, no references to the removed toggle. Update `docs/` with a short `GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_SUMMARY.md` (what changed, files touched, the new routing thresholds, the rename map, the git-bar/merge endpoints, and the WSL-rebuild reminder for the classify + git endpoints).

---

## 8. Acceptance criteria
- **A1.** No Agent/Ralph toggle anywhere in the UI. One chat.
- **A2.** A short/question/single-file message → normal agent turn, no chip, no LLM-classify call (heuristic short-circuit).
- **A3.** A clearly-big message ("build the whole onboarding flow and test every screen on marionette overnight") → loop auto-fires WITH an Undo snackbar.
- **A4.** A borderline message → suggestion chip with a reason; "Run on Autopilot" starts a loop; "Just chat" sends a normal turn and stops suggesting for the session.
- **A5.** "Run on Autopilot" manual action + `/autopilot`/`/auto` always start a loop regardless of classifier (G4).
- **A6.** `/ralph …` still works (hidden back-compat).
- **A7.** Every Autopilot feature still reachable: queue screen (reorder + per-entry ETAs), status pill (`+N queued` + ETA-to-finish), composer status strip, PRD sheet, all 5 screens, Oracle-Prime.
- **A8.** No user-facing "Ralph" text remains; Settings reads "Default Autopilot Model".
- **A9.** Classifier never blocks > timeout; on any failure it degrades to `agent` (or `suggest` if Stage-1 was strong) — never errors the send.
- **A10.** `flutter analyze` clean, `flutter test` green.
- **A11.** A collapsible git bar shows Pull + Push on any repo-backed chat and collapses while typing.
- **A12.** A finished Autopilot loop shows "Review & Merge"; the sheet offers **Merge & push** (default) and **Create PR** (secondary), with a pre-selected, overridable, self-remembering target branch.
- **A13.** With `git_publish.auto_on_finish` ON, a finished loop auto-publishes (merge&push or PR) + sends a notification; with it OFF, nothing lands without a tap. PR-opened branches can still be self-merged later via "Merge & push".
- **A14.** No force-push anywhere; protected-branch guard respected; conflicts surface a clear error (AI-Solve resolution is PRD D).

---

## 9. Risks & mitigations
- **R1 — Over-triggering loops.** Mitigated by: heuristic short-circuit to agent for short/question/single-file; LLM `suggest` (not auto) for the 0.60–0.90 band; auto-fire ONLY ≥ 0.90; Undo snackbar on auto-fire; "Just chat" soft-bias.
- **R2 — Under-triggering (loops never fire when wanted).** Mitigated by: always-on manual "Run on Autopilot" button + `/autopilot`/`/auto` commands; strong-keyword heuristics; the suggestion chip surfaces the option even on medium confidence.
- **R3 — Classifier latency.** Hard 12s cap; subtle spinner; degrade to heuristic on timeout. Most sends short-circuit with zero network.
- **R4 — Rename breaks wiring.** Strict "display strings only" rule + per-hit review of `rg "Ralph"`; identifiers/endpoints/keys untouched (same safe approach as the GoCode rebrand).
- **R5 — Editing live WSL Python.** The classify endpoint is an OVERLAY edit only; the loop must NOT ssh into WSL. Human triggers the rebuild (runbook §2.5).
- **R6 — Removing `composer_mode` leaves dangling refs.** Phase 5 explicitly gates on `flutter analyze` clean and rewritten tests.

## 10. Rollback
- The classify endpoint is additive — disabling the client call (feature-flag the `_send` rework to always route `agent` unless slash/manual) reverts to plain chat without the loop auto-fire. The rename is cosmetic and reversible via the §5.2 map in reverse. The toggle deletion is the only non-trivial revert (restore from git history if needed).
- The git bar / merge feature (§11–§13) is additive UI + additive endpoints — feature-flag the git bar off to revert.

---

## 11. Git bar + Review/Merge/Push (added 2026-06-02)

> **Context:** audit on 2026-06-02 confirmed the app has NO git pull / push / merge / PR UI
> today, and an Autopilot (Ralph) loop **only commits locally** on its `ralph/<timestamp>`
> branch inside the server sandbox — there is no way for the user to get that work onto their
> remote. This section closes that gap as part of the unified-chat feature.
>
> **Dependency:** the per-project + global defaults this feature reads (default target branch,
> "Create PR vs Merge & push" default, "auto-publish on loop finish" toggle) are OWNED by the
> separate **Project Settings PRD (C)**, which is queued BEFORE this PRD. If C has shipped, read
> those defaults from it (`GET /api/v1/settings` global + per-project override). If C is somehow
> not present at build time, fall back to: target = repo default branch, mode = **Merge & push**
> (Create PR OFF by default), auto-publish = OFF. Never hard-block on C.

### 11.1 The collapsible git bar (chat page)
A slim, elegant bar on the chat screen (above the composer, below the message list). Behaviour:
- **Collapses while the user is typing** (composer focused / non-empty) → shrinks to a single
  small git glyph so it's never in the way. **Expands when the composer is idle/empty.**
- Always shows two primary actions when a repo is attached to the conversation: **Pull** and
  **Push**. These operate on the conversation's current sandbox branch.
- Shows a third action — **"Review & Merge"** — ONLY when the conversation has an Autopilot
  loop branch (`ralph/<timestamp>`) with commits that are mergeable into the target branch
  (i.e. a finished/finishable loop). Hidden otherwise so normal chats aren't cluttered.
- Muted/disabled (with a tooltip) when there's no repo, no remote, or a git op is already
  in flight. Never blocks the composer.

### 11.2 Pull
- `Pull` → `POST /api/v1/git/pull` `{conversation_id}`. Server runs `git pull --rebase --autostash`
  inside the sandbox on the current branch. On clean result → success snackbar + refresh.
- On **conflict** → does NOT auto-resolve here (that's the AI-Solve flow, owned by the Notify
  Pull-Before-Push PRD D); surface an error snackbar "Pull hit a conflict — resolve in chat" and,
  if D has shipped, offer its **Acknowledge / AI-Solve** affordance. Keep this PRD's Pull simple:
  clean pull or clear error. (Cross-ref PRD D §conflict.)

### 11.3 Push
- `Push` → `POST /api/v1/git/push` `{conversation_id, branch?}`. Server runs a plain
  fast-forward `git push <remote> <branch>` (NEVER `--force`). `branch` defaults to the current
  sandbox branch; the bar shows it and lets the user retarget via the §11.5 picker.
- Non-FF rejection → error snackbar "Remote moved — Pull first." (No auto-pull here; that's D.)

### 11.4 Review & Merge (the Autopilot headline)
Tapping **Review & Merge** opens a bottom sheet:
- **Header:** "Merge Autopilot work" + the source branch (`ralph/<timestamp>`) + commit count.
- **Optional diff preview:** a summarised changed-files list (`GET /api/v1/git/diff?conversation_id=…`
  → files + insertions/deletions). Full per-file diff is a nice-to-have, not required for v1.
- **Target branch row (§11.5):** pre-filled with the project default, tappable to change.
- **Two actions side by side (per the user's decision):**
  1. **Merge & push** (DEFAULT for most repos) → `POST /api/v1/git/merge` `{conversation_id,
     source_branch, target_branch}` → server merges `source → target` (no-FF merge commit) and
     pushes `target` to remote. One tap = on the remote's target branch.
  2. **Create PR** (the safe/team option, OFF by default) → `POST /api/v1/git/pull-request`
     `{conversation_id, source_branch, target_branch, title?, body?}` → server pushes the
     `ralph/*` branch to remote and opens a PR (GitHub/GitLab) `source → target`. Returns the PR
     URL (open in browser / copy). **After a PR is opened, the user can STILL press "Merge & push"
     later to self-merge it** (the merge action is independent of whether a PR exists).
- Which action is **primary/highlighted** is driven by the project/global default
  (`git_publish.mode = merge_push | create_pr`, from PRD C; fallback `merge_push`). The other is
  always present as the secondary action. So a solo-repo user taps one button to land on their
  branch; a team-repo user defaults to PR but can still self-merge.

### 11.5 Target branch selection (per the user's decision)
- The target branch defaults to the **project-level default branch** (PRD C), else the repo's
  HEAD/main branch.
- The merge sheet ALWAYS shows a **branch picker with the default already selected/highlighted**,
  so the user can change it in one tap if needed, OR just submit with the pre-selected default in
  one extra tap (no forced typing).
- **When the user picks a different branch, remember it** as the new project default (write-through
  to PRD C's per-project setting if present; else remember device-locally per repo). So: default
  on the project level, but it self-updates on change, and is always overridable per-merge.
- Branch list comes from `GET /api/v1/git/branches/search?conversation_id=…` (the not-yet-built
  read-only endpoint referenced in `project_detail_screen.dart`); free-text fallback if it 404s.

### 11.6 Auto-publish on loop finish (per the user's decision)
- DEFAULT: **explicit tap** — a finished Autopilot loop surfaces the "Review & Merge" affordance;
  nothing lands automatically.
- BUT a setting (owned by PRD C, both **global** and **per-project**) — `git_publish.auto_on_finish`
  — when ON, makes a finished Autopilot loop **automatically Merge & push to the target branch**
  (or open a PR, per `git_publish.mode`) WITHOUT a tap. This is for users who want "never lose the
  code, pick it up on my computer anytime." Still respects the branch guard (never auto-publish to
  a protected branch unless separately allowed, mirroring the Notify PRD's posture) and the
  pull-before-push safety (PRD D) so an auto-publish never force-pushes or clobbers remote work.
- When `auto_on_finish` fires, send a phone notification ("Autopilot finished — merged to `<branch>`
  and pushed") so the user knows. On any failure (conflict / non-FF) → fall back to the explicit
  "Review & Merge" affordance + an `error` notification (never silently lose work).

### 11.7 Server endpoints (NEW, additive overlay — WSL rebuild required)
All under `/api/v1/git` (additive; none exist today). Auth: same per-user JWT as conversations.
Each operates inside the caller's JWT-isolated sandbox for `conversation_id`.

| Endpoint | Body | Action |
|---|---|---|
| `POST /api/v1/git/pull` | `{conversation_id}` | `git pull --rebase --autostash` on current branch; clean or error (no auto-resolve here). |
| `POST /api/v1/git/push` | `{conversation_id, branch?}` | FF-only `git push`; never `--force`. |
| `GET /api/v1/git/diff` | `?conversation_id&source_branch?&target_branch?` | Changed-files summary for the merge sheet. |
| `POST /api/v1/git/merge` | `{conversation_id, source_branch, target_branch}` | Merge source→target (merge commit) + push target. |
| `POST /api/v1/git/pull-request` | `{conversation_id, source_branch, target_branch, title?, body?}` | Push source branch + open GitHub/GitLab PR; return URL. |
| `GET /api/v1/git/branches/search` | `?conversation_id&query?` | Read-only branch list for the picker (also unblocks the existing `project_detail_screen.dart` TODO). |

- PR creation uses the user's existing linked-provider OAuth token (GitHub/GitLab) already on the
  server (`github_oauth_user_auth.dart` references `/git/repositories/search` — the token exists).
- Every write endpoint: branch guard (refuse protected-branch direct merge/push unless allowed),
  no force-push ever, structured error JSON `{reason, detail}` the app maps to a clear message.

### 11.8 Files (Flutter)
- NEW `pockethands/lib/features/conversations/git_bar.dart` — the collapsible bar widget
  (key `ValueKey('chat-git-bar')`), collapse-on-typing logic.
- NEW `pockethands/lib/features/conversations/review_merge_sheet.dart` — the merge/PR bottom sheet.
- NEW `pockethands/lib/services/git_ops_api.dart` — typed client for the 6 `/api/v1/git/*` endpoints.
- EDIT `chat_screen.dart` — mount the git bar; show "Review & Merge" when an Autopilot loop branch
  is mergeable; wire auto-publish-on-finish (reads PRD C settings).
