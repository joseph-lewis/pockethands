---
tags: [test-report, pockethands, openhands, gate3, flutter, e2e]
date: 2026-06-02
prd: OPENHANDS_AGENT_WEDGE_FIRST_TURN
gate: GATE3_FLUTTER_APP_E2E
result: PASS
---

# GATE3 — End-to-end through the GoCode (Flutter) app, API-equivalent

> **Result: PASS.** A real chat — replicated as the **exact API path the GoCode Flutter
> app uses** — with **the user's normal model** (`openai/cp/claude-opus-4-7`), sending a
> message that requires the agent to **read/edit a file**, receives a **real response**:
> the agent created `GATE3_MARKER.txt`, read it back, and replied
> *"The file was created and read back successfully. Its exact contents are: `GATE3_E2E_OK`"*.
> `send-message` returned **HTTP 200** in **0.88 s** (async) and the conversation
> `execution_status` transitioned `idle → running → finished` (NOT stuck `running`).

## PRD acceptance text (verbatim)

> **GATE 3 — End-to-end through the Flutter app (human-verifiable).** A real chat in the
> GoCode app, with the user's normal model, sending a message that requires the agent to
> read/edit a file, receives a real response in the chat UI. (Ralph should script the
> API-equivalent of this and ALSO leave clear instructions for the human to confirm in-app.)

GATE1 (`2026-06-02-GATE1-tool-turn-completes.md`) and GATE2
(`2026-06-02-GATE2-send-message-200.md`) already passed.

## Why this is faithfully "a real GoCode app chat"

The script reproduces the **exact request shape the Flutter app emits**, verified against
`pockethands/lib/features/conversations/new_chat/new_app_conversation_service.dart`:

- **Endpoint:** `POST /api/v1/app-conversations/stream-start` then the composer's
  `POST /api/v1/app-conversations/{id}/send-message` — the same two calls the app makes
  (new chat → type → Send).
- **User's normal model — NOT hard-coded.** The app's `StartConversationRequest.llmModel`
  is *optional* ("server falls back to the user's active profile" — see the service's
  doc-comment). The script therefore **omits `llm_model`**, so the server resolves the
  user's own default exactly as the app does. That default is
  `agent_settings.llm.model = openai/cp/claude-opus-4-7` (from `GET /api/v1/settings`), and
  the live conversation's `full_state` confirms the agent ran on
  **`openai/cp/claude-opus-4-7`**. This is the literal "user's normal model," not the
  T3-fixed `sonnet` profile target GATE1/GATE2 used — so GATE3 independently exercises a
  second working model on the real default path.
- **`initial_message`/`run` shaping, `selected_repository`, `git_provider:"github"`,
  `trigger`** all match the app's `toJson()` output.

## What was sent (the "message requiring a file read/edit")

Prompt (typed into the composer equivalent):

> *Create a file named `GATE3_MARKER.txt` in the repo root containing exactly the single
> line `GATE3_E2E_OK`, then read the file back and reply with its exact contents.*

This is **stronger than GATE1** (which only *read* `AGENTS.md`): it forces a file **edit**
(create/write) **and** a read-back, so both tool families are exercised.

## Result — what the agent actually did (live events)

| Acceptance criterion | Required | Observed | Verdict |
|---|---|---|---|
| Real GoCode chat path (stream-start + send-message) | yes | both calls, app-equivalent payloads | ✅ |
| User's **normal** model | resolved default | `openai/cp/claude-opus-4-7` (server-resolved, `full_state`-confirmed) | ✅ |
| Message requires file **read/edit** | yes | create + read-back prompt | ✅ |
| Agent `ActionEvent` (edit) | ≥1 | `file_editor create /workspace/project/pockethands/GATE3_MARKER.txt` (`file_text="GATE3_E2E_OK\n"`) | ✅ |
| Agent `ActionEvent` (read) | ≥1 | `terminal cat /workspace/project/pockethands/GATE3_MARKER.txt` | ✅ |
| `ObservationEvent`s (tools executed) | yes | 2 (file_editor + terminal results) | ✅ |
| Final agent `MessageEvent` = **real response** | yes | *"The file was created and read back successfully. Its exact contents are: ```GATE3_E2E_OK```"* | ✅ |
| `execution_status` finished/idle (not stuck `running`) | finished | transitions `['idle','running','finished','finished']`, last = **finished** | ✅ |
| `send-message` HTTP | 200 | **200** in 0.88 s (async/200-immediate) | ✅ |
| Completes within 120s | ≤120s | full turn well inside the poll window | ✅ |

### Event summary (live, from `events/search`)

```
TOTAL_EVENTS 16
  EVT source=agent       kind=ActionEvent                  n=2   <-- file_editor (create) + terminal (read)
  EVT source=agent       kind=MessageEvent                 n=1   <-- the real chat reply
  EVT source=agent       kind=SystemPromptEvent            n=1
  EVT source=environment kind=ConversationStateUpdateEvent n=9
  EVT source=environment kind=ObservationEvent             n=2   <-- both tools executed
  EVT source=user        kind=MessageEvent                 n=1
AGENT_ACTION_EVENTS 2
STATUS_TRANSITIONS ['idle', 'running', 'finished', 'finished']
LAST_EXECUTION_STATUS finished
ASSISTANT_TEXT_SNIPPET The file was created and read back successfully. Its exact contents are: ```GATE3_E2E_OK```
MARKER_IN_ASSISTANT YES
GATE3_RESULT=PASS
```

## Run log (verbatim, `.ralph/iterations/iter-005/gate3-run.log`)

```
===== GATE3 START 2026-06-02T01:51:37Z =====
repo=joseph-lewis/pockethands  (llm_model OMITTED — server resolves user's normal/active model)
USER_NORMAL_MODEL=openai/cp/claude-opus-4-7
stream-start HTTP=200
task_id=a243fd243fdf433dade984f1d50cfb71
READY conv_id=b7351187575442d69757c2cf8b5ff3d5
waiting 45s for sandbox events handler warmup + repo clone...
before-events: 1 events
send-message: HTTP=200 curl_time_total=0.884697s wall=0.903s
... (event summary above) ...
GATE3_RESULT=PASS
final agent-server container count: 3
===== GATE3 DONE 2026-06-02T01:53:40Z =====
```

Note: a first run (conv `76242c71…`) had the prompt in **both** `initial_message` and a
duplicate `send-message`, which left the *second* turn mid-flight when cleanup removed the
sandbox (trailing `running`). The script was corrected to a **single clean composer turn**
(blank stream-start → one `send-message`) — the run above — which settles cleanly to
`finished`. Both runs produced the correct file-edit + marker response; only the status
tail differed.

## Setup

- **Server:** `https://oh.jeltechsolutions.com` (WSL host `mvrassist-com`, 100.74.102.102, via Tailscale).
- **Model:** `openai/cp/claude-opus-4-7` — the **user's normal/default** model, server-resolved (not specified by the client).
- **Repo cloned into sandbox:** `joseph-lewis/pockethands`.
- **Auth:** user JWT (`/home/claude/joseph-lewis-jwt.txt`).
- **Script:** `.ralph/iterations/iter-005/gate3_flutter_app_e2e.sh` (run on the WSL host; iter dir is gitignored — substance embedded inline here).

## Sandbox hygiene (GATE5 precondition)

Baseline 3 `oh-agent-server-*` containers → created 1 (`oh-agent-server-1tqwmIKBe18FZLOdx6mtQ5`)
→ `docker rm -f` → back to **3**. No leak. (The earlier exploratory run's sandbox
`oh-agent-server-2wa59…` was likewise removed; count stayed at 3.) Host 18 GiB free.

---

## Human in-app verification (do this in the GoCode Flutter app to confirm the UI path)

The API path is proven above. To confirm the **same behavior in the actual app UI** (the
part only a human with the running app can see):

1. **Launch the GoCode app** (`pockethands/`) — `flutter run` on a connected device/emulator,
   or open the installed build. Sign in as the normal user (Joseph).
2. **Start a new chat** on the `joseph-lewis/pockethands` project (or any project that has a
   repo to clone). Do **not** change the model in the composer — leave it on the default so
   the app uses your **normal model** (`openai/cp/claude-opus-4-7`), exactly as scripted.
3. Wait for the sandbox to come up (the app shows the chat as ready / stops the
   "starting sandbox" state).
4. **Type and send this message** in the composer:
   > `Create a file named GATE3_MARKER.txt in the repo root containing exactly the single line GATE3_E2E_OK, then read the file back and reply with its exact contents.`
5. **Expected (PASS) in the chat UI, within ~1–2 minutes:**
   - The message shows as sent (no infinite spinner, **no silent no-response** — the bug
     this PRD fixes).
   - You see the agent **act**: a file-edit/tool step (creating `GATE3_MARKER.txt`) and a
     read step (the app surfaces these as activity/tool cards).
   - A **final assistant reply** appears containing **`GATE3_E2E_OK`** — e.g. *"The file was
     created and read back successfully. Its exact contents are: `GATE3_E2E_OK`."*
   - The chat returns to idle/ready (not stuck "running"/"thinking" forever).
6. **FAIL signs** (report back if seen): message sent but no reply ever arrives; spinner
   forever; an error toast; or a reply that never mentions `GATE3_E2E_OK` / claims it could
   not use tools. Any of these would indicate a regression of the first-turn wedge on the
   user's normal model.

> Optional cleanup: the created `GATE3_MARKER.txt` lives only in the ephemeral sandbox
> (it is not committed/pushed), so it disappears when the sandbox is reaped. Nothing to undo.

## Conclusion

GATE3 is satisfied. The user-visible GoCode-app symptom from the PRD — *"open a chat, pick a
working model, send a message → nothing ever comes back"* — **does not reproduce** on the
user's normal model via the app's real API path. A tool-requiring (read **and** edit) message
produces real `ActionEvent`s, a correct file-edit, a real assistant reply echoing the marker,
`execution_status: finished`, and a `send-message` 200. In-app human confirmation steps are
provided above.

**Next:** `GATE4_RALPH_LOOP_3_CLEAN_ITERS` — restart the `openhands-conversation` runner
against the live server and confirm ≥3 consecutive clean iters.
