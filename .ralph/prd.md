# POCKETHANDS_RALPH_MULTI_MODEL_RUNNER

> Make Ralph work for **any** LLM the user has access to — not just Claude
> Code via the Anthropic CLI — by adding a new `runner.kind =
> "openhands-conversation"` that drives the loop through a per-user
> OpenHands conversation using the user's existing LLM profile. Backed
> by a new per-user **"Default Ralph Wiggums Loop Model"** setting in
> the PocketHands app. Inherits all existing per-user JWT / sandbox /
> MCP isolation. No Claude-specific plumbing in the new runner.

---

## 0. TL;DR (for the reviewer who skims)

- **Today**: Ralph has two runners — `claude-tmux` (drives Claude
  Code via tmux send-keys, Mac-only, requires Anthropic CLI + a Claude
  subscription) and `python` (calls an OpenAI-compatible
  `/chat/completions` endpoint directly, no MCPs, no skills). Both
  ship on the Mac side; the WSL server-side Ralph supervisor at
  `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`
  re-uses the same scripts.
- **Problem**: A user who pays for GPT-4 / Gemini / DeepSeek / a local
  Ollama instance / anything-not-Claude can't run Ralph. The
  `claude-tmux` runner is the only one that gets MCPs and the
  loop-body skill set. The `python` runner has zero MCPs and zero
  skills — it's a thin chat-completions wrapper, useless for the
  PocketHands workflow.
- **Fix**: A third runner kind, `openhands-conversation`, drives each
  Ralph iter as **a user-turn into a server-managed OpenHands
  conversation**. That conversation runs in the user's existing
  per-user docker sandbox (already JWT-isolated), uses the user's
  active LlmProfile (any model OpenHands supports), and has access to
  the user's per-user MCP set. Ralph just becomes the "outer loop"
  that feeds prompts and reads markers.
- **UX**: In the PocketHands app → Settings → LLM Profiles, add a
  **"Default Ralph Wiggums Loop Model"** picker that selects which
  profile Ralph uses when the user starts a loop. Per-user, server-
  persisted, hot-swappable. The Ralph start endpoint reads this
  preference and writes it into the loop's `.ralph/config.json` on
  init.
- **Isolation guarantee**: A Ralph loop for user A creates an OH
  conversation in user A's sandbox via the JWT they hold. User B's
  loops cannot read, write, or interfere with it — same isolation
  story the chat path has shipped under
  `OPENHANDS_AUTH_STRATEGY=github_oauth` since Phase D.
- **What is explicitly out of scope**: Replacing the
  `claude-tmux` runner. Tearing down the `python` runner. Anything
  that requires Anthropic ToS-violating subscription OAuth. Per-user
  MCP-catalog wiring (that's
  `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md`'s job — we depend on it
  but don't deliver it).

---

## 1. Why we're doing this

### 1.1 User pain (verbatim ask)

From the user, 2026-05-27:

> Make it usuable for ANY AI model I choose! Maybe also make it a
> setting in the app, that chooses the standard model Ralph can have
> access to, they obviously need to have access to the model. Allow
> them to assign any model for their ralph loops that they have
> access to. Ralph and all future ralph loop sessions for that user
> will use this model. Use the full terminology in the pockethands
> settings like "Default Ralph Wiggums Loop Model" or something like
> that?
>
> Make sure ralph is per user on the per docker session for the
> user! that way one ralph session doesn't effect another from
> another user using ralph on pockethands, its all separate and
> isolated per docker session / container right of the user?
>
> A. "BYOK + new runner" PRD — Spec out runner.kind=openhands-
> conversation that drives Ralph loops through OpenHands
> conversations using the user's existing LLM profile. No Claude-
> specific plumbing. Works for any model. Inherits all your isolation
> /MCP/entitlements work. Buildable in days, not weeks.

### 1.2 Strategic case

PocketHands is "Ralph as a phone app". If Ralph only works with a
Claude Max sub, the entire product is gated on one vendor's ToS and
one vendor's pricing. We already eat the cost of a sandbox per user
and an MCP per user; making Ralph BYOK-model is the last leg to
"any user, any model, fully isolated".

### 1.3 Why a new runner kind and not "patch python runner"

The existing `python` runner is a 25K-LOC OpenAI-tool-call dispatcher
(`ralph_runner.py`). It hard-codes the tool surface (`read_file`,
`write_file`, `edit_file`, `run_shell`, `list_dir`, `done`) and has
zero awareness of MCPs, skills, the user's microagents, or sandbox
state. To give it parity with `claude-tmux` we'd have to reimplement
half of OpenHands inside it. OpenHands already implements all of
that; we just need to drive it.

---

## 2. Scope

### 2.1 In scope (this PRD)

1. **A new runner kind** — `runner.kind = "openhands-conversation"`
   — registered as a third `case` arm in:
   - `_loop_inner.sh` (main loop dispatch, lines 350–394).
   - `ralph_answer_question.sh` (oracle Q&A dispatch, lines 69–94).
   - `ralph_run.sh` (pre-flight binary-exists check, lines 159–190).
2. **A new runner script** — `ralph_runner_openhands.sh` — that
   takes the same `--prompt-file`, `--workspace`, `--idle-timeout-
   sec`, `--total-timeout-sec` contract as the other runners,
   drives an OH conversation via curl + jq, and emits the
   `RALPH_*` exit marker on the last line of stdout.
3. **A `runner.openhands` config sub-block** in `.ralph/config.json`
   capturing base URL, JWT env var, profile name, repo+branch,
   conversation reuse policy, timeouts.
4. **Quota / API-offline detection** for the OpenHands error
   envelopes (provider 429s propagated up, sandbox crash, agent
   `error` state) — added to `_iter_log_indicates_quota_blocked()`
   and `_iter_log_indicates_api_offline()` in `_loop_inner.sh`.
5. **Mac-side and WSL-side propagation** — script changes deploy to
   `/Users/bigsms/.cursor/skills/ralph/scripts/` (Mac) AND to the
   WSL Ralph install reached by `ralph_supervisor.py`.
6. **Server-side**: a new `default_ralph_runner_profile` field on
   the user's Settings, plus a `GET/PUT` endpoint for it, plus
   `start_loop()` in `ralph_supervisor.py` reading it as the
   default `--model-override`.
7. **Flutter UI**: a "Default Ralph Wiggums Loop Model" picker in
   the LLM Profiles screen (`llm_profiles_screen.dart`), bound to
   the new setting. Per-user, persists across sessions.
8. **Tests**: bash unit tests for the new runner's marker grep, a
   Dart test for the new picker, a server-side test for the new
   setting endpoint.
9. **Docs**: update `AGENTS.md` runner-kind list, update
   `pockethands/docs/RALPH_QUEUE_REPOP_BUG_FIX.md` cross-refs if
   the queue.json shape changes (it shouldn't — `init_args` is
   already a passthrough).

### 2.2 Out of scope (will NOT be done in this PRD)

- Removing `claude-tmux` or `python` runners. They stay; users pick.
- Anthropic-subscription OAuth (ToS violation, see
  `POCKETHANDS_LLM_PROFILES_OVERHAUL.md`).
- Per-user MCP catalog isolation — that's
  `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md`. We depend on its work
  for the "Ralph gets the user's MCPs" story but we don't deliver
  it here. If that PRD hasn't shipped when this one runs, the new
  runner still works — it just sees the current shared MCP set,
  same as `claude-tmux` does today.
- A WebSocket events channel for the new runner. Polling REST is
  fine for v1 (already documented as the v1 path in the chat
  client). WebSocket is a v2 perf nicety.
- A "Ralph as a chat" UI inside PocketHands. The loop still runs
  outside the app; the app only picks the model and shows status.
- Multi-conversation Ralph (one OH conversation per iter vs one per
  whole loop). v1 uses **one conversation per loop**, reused across
  iters via `conversation_id` persistence in `state.json`. That
  matches `claude-tmux`'s "one persistent pane per loop" model and
  preserves agent context across iters.

---

## 3. Goals & non-goals

### 3.1 Goals (must)

- G1. A user with a working `LlmProfile` (any provider OpenHands
  supports — OpenAI, Anthropic API, Google, Groq, OpenRouter,
  Ollama, etc.) can pick that profile in the app and start a Ralph
  loop without touching the Anthropic CLI or any tmux.
- G2. The model choice is per-user, persisted server-side under
  `~/.openhands/users/github:<id>/settings.json`, surfaced in the
  app as a single setting labelled exactly **"Default Ralph
  Wiggums Loop Model"** (with helper text "Ralph and all future
  Ralph loop sessions for your account will use this model").
- G3. Two users running Ralph at the same time on the same WSL host
  hit two different sandbox containers and two different OH
  conversations. Neither can read the other's `.ralph/`, prompts,
  outputs, or sandbox files. (Cite: `GitHubOAuthUserAuth` namespace
  + per-conversation `sandbox_id` already enforce this — we just
  need to not break it.)
- G4. The new runner has parity with `claude-tmux` on the four
  contract points: writes to `$ITER_LOG`, exits with a `RALPH_*`
  marker on the last line, respects `--prompt-file` and
  `--workspace`, honours both idle and total timeouts.
- G5. Quota / 429 / sandbox-down / agent-error states classify as
  `RALPH_API_OFFLINE` (no failure count, sleep + retry every 60s),
  the same way Claude quota does today.
- G6. End-to-end: a brand-new user can install PocketHands, log in
  with GitHub, add their OpenAI API key as an LlmProfile, pick it
  as "Default Ralph Wiggums Loop Model", click Start Ralph on a
  queued PRD, and a loop runs to completion against their model
  inside their sandbox. Zero `claude` binary, zero tmux, zero
  Anthropic auth.

### 3.2 Non-goals (won't)

- N1. **Identical behaviour to `claude-tmux`.** Different models will
  produce different code. The runner just needs to be functional
  and isolated, not output-identical.
- N2. **Auto-promote between runner kinds.** If a user has a
  Claude sub AND a GPT key, the app does NOT try to "pick the
  best". The user picks one default. (We can add a per-loop
  override later if anyone asks.)
- N3. **Local-only runners.** Ollama works fine via OH as long as
  the user's profile has a `base_url` reachable from the WSL
  sandbox. We don't ship a "local Ralph" runner that bypasses OH.
  If that ever ships, it's a fourth `runner.kind`, not this one.
- N4. **Migrating existing `claude-tmux` loops to the new kind
  mid-flight.** A loop's `runner.kind` is fixed at `ralph_init.sh`
  time. Changing the user's default mid-loop does not affect the
  running loop.

---

## 4. Architecture

### 4.1 The "outer loop / inner agent" split today (recap)

```
┌───────────────────────── Ralph driver (bash) ──────────────────────────┐
│                                                                        │
│  ralph_run.sh ──spawns──> _loop_inner.sh ──per-iter──>                 │
│                                          ┌──────────────────────────┐  │
│                                          │ case "$RUNNER_KIND" in   │  │
│                                          │   python) ralph_runner.py│  │
│                                          │   claude-tmux) …_claude.sh│  │
│                                          │   *) warn + default      │  │
│                                          │ esac                     │  │
│                                          └──────────────────────────┘  │
│         │                                                              │
│         └─── reads $ITER_LOG, parses last EXIT_MARKER, advances        │
│              state.json, archives iter dir, decides quota/offline/…   │
└────────────────────────────────────────────────────────────────────────┘
```

Runner contract (already a clean seam, recon §A):

| Input | Form |
|---|---|
| `--prompt-file` | absolute path to a `.md` of the iter prompt |
| `--workspace` | absolute path of the project (== `$PROJECT_ROOT`) |
| `--idle-timeout-sec` | watchdog — kill if no output for this long |
| `--total-timeout-sec` | hard ceiling regardless of activity |
| `--verbose` | log to stdout/stderr; loop captures into `$ITER_LOG` |

Output contract:

| Output | Form |
|---|---|
| stdout/stderr | free-form; the driver only greps the last 200 lines |
| **last line** | one of `RALPH_ITER_OK \| RALPH_ITER_FAIL \| RALPH_QUESTION \| RALPH_ALL_DONE \| RALPH_WRONG_BRANCH \| RALPH_BLOCKED \| RALPH_ORACLE_OK \| RALPH_ORACLE_DUPLICATE \| RALPH_ORACLE_FAIL` |
| exit code | `0` on clean termination; non-zero is treated as `RALPH_ITER_FAIL` unless a `RALPH_API_OFFLINE` fingerprint matches |

### 4.2 The new arm — `openhands-conversation`

```
┌──────────────────── ralph_runner_openhands.sh (new) ───────────────────┐
│ 1. read .ralph/config.json → runner.openhands.{base_url, jwt_env,      │
│    profile_name, selected_repository, selected_branch,                 │
│    conversation_id, system_message_suffix, poll_interval_sec}          │
│ 2. if conversation_id is null:                                         │
│      POST /api/v1/app-conversations                                    │
│        { selected_repository, selected_branch, llm_model: profile,     │
│          initial_message: <prompt-file contents>,                      │
│          system_message_suffix: <…with the exit-marker contract…>,     │
│          title: "Ralph loop #<iter>" }                                 │
│      → got conversation_id, store back into state.json                 │
│    else:                                                               │
│      POST /api/v1/app-conversations/{id}/send-message                  │
│        { role:"user", content:[{type:"text",text:<prompt-file>}],      │
│          run:true }                                                    │
│ 3. poll loop:                                                          │
│      every poll_interval_sec, GET /api/v1/conversation/{id}/events/    │
│        search?sort_order=TIMESTAMP&timestamp__gte=<cursor>             │
│      append assistant message bodies to stdout (the driver captures)   │
│      reset idle clock on each new event                                │
│ 4. termination triggers:                                               │
│      - last assistant message contains a RALPH_* marker on its own     │
│        last line  →  echo that line, exit 0                            │
│      - agent enters execution_status=awaiting_user_input AND we have  │
│        already supplied prompt  →  treat as RALPH_QUESTION             │
│      - sandbox_status transitions to ERROR or DOWN  →  echo            │
│        RALPH_API_OFFLINE token to stdout, exit 0 (driver handles)      │
│      - idle timeout exceeded  →  echo nothing special, exit 124 (let  │
│        driver classify as ITER_HUNG → RALPH_ITER_FAIL)                 │
│      - total timeout exceeded  →  same                                 │
└────────────────────────────────────────────────────────────────────────┘
```

The new runner stays in bash + jq because every other runner is. No
new language dependencies; no Python. It needs only: `curl`, `jq`,
`date -u +%Y-%m-%dT%H:%M:%S.%NZ` (or BSD-`date` equivalent which the
existing scripts already handle).

### 4.3 Per-loop conversation reuse

A Ralph loop runs N iters back-to-back. Each iter needs the LLM to
remember prior decisions. Today `claude-tmux` does this for free by
reusing the same tmux pane (Claude Code's conversation history is
in-process). The new runner must do the analogous thing by reusing
**one OH conversation per loop**:

- First iter: create conversation, store `conversation_id` in
  `state.json`. The supervisor's `_load_loop_state()` already reads
  arbitrary JSON fields back — adding `runner_conversation_id` is
  forward-compatible.
- Subsequent iters: send a user-turn into that same conversation
  via `/send-message`. The OH conversation persists agent memory
  across turns automatically.
- Loop end (`RALPH_ALL_DONE`): no special teardown — the
  conversation stays in the user's history. They can browse it in
  the app later. If they want it gone, they delete it normally.

### 4.4 Why not one conversation per iter

Two reasons:
- **Cost** — every new conversation pays the system-prompt and
  microagents tax up-front. Reusing the conversation reuses the
  cache (most providers).
- **Continuity** — Ralph's loop_body.md prompt references "the
  guardrails learned from prior iters". An LLM with no memory of
  iter N-1 will redo work or make the same mistakes.

The downside is **conversation drift** for very long loops. If a
loop hits 200+ iters, the conversation will balloon. We accept that
for v1 — it's the same drift `claude-tmux` already eats. A
"compact / fork conversation every K iters" optimisation can land
later as a separate PRD.

---

## 5. Phase 0 — Pre-flight: confirm seams haven't bit-rotted

Before any code lands, verify the seams the recon found:

- **PF1.** `_loop_inner.sh` still has the runner-kind `case` block at
  lines 350–394 and reads `RUNNER_KIND` from `.ralph/config.json`'s
  `runner.kind`. If lines have shifted: re-find by grep
  `'case "$RUNNER_KIND"'`. Don't hand-edit a stale line number.
- **PF2.** `ralph_answer_question.sh` still dispatches on
  `runner.kind`. Lines 69–94 today.
- **PF3.** `ralph_run.sh` still has the binary-exists pre-flight at
  lines 159–190. (Adding a `curl` and `jq` check to the new arm.)
- **PF4.** `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`
  still calls `ralph_init.sh --model-override <m>`. (Confirms our
  setting can flow through `init_args`.)
- **PF5.** `pockethands/lib/features/conversations/profiles_service.dart`
  still has `ProfilesService` + `LlmProfile` with `name`, `model`,
  `baseUrl`, `apiKeySet` and the `list()` method returns
  `activeProfile`.
- **PF6.** The three OH endpoints exist and return the shapes the
  recon documented:
  - `POST /api/v1/app-conversations` accepting `selected_repository`,
    `selected_branch`, `initial_message`, `llm_model`,
    `system_message_suffix`, `title`.
  - `POST /api/v1/app-conversations/{id}/send-message` accepting
    `{role,content:[{type,text}],run}`.
  - `GET /api/v1/conversation/{id}/events/search` accepting
    `sort_order`, `limit`, `timestamp__gte`.

If any of PF1–PF6 has bit-rotted, **stop and raise a
`RALPH_QUESTION`** asking for guidance — don't paper over it.


---

## 6. Phase 1 — Config schema (the contract between settings and runner)

### 6.1 `.ralph/config.json` additions

Today's runner block (`config.json:21-67`):

```jsonc
"runner": {
  "kind": "claude-tmux",
  "_kind_options": ["claude-tmux", "python"],
  "mcps": { "required": ["sentinel"], "optional": ["obsidian", "mempalace"] },
  "claude_idle_timeout_sec": 300,
  "claude_total_timeout_sec": 1800,
  "preset": "ai2",
  "endpoint": "https://ai2.jeltechsolutions.com/v1",
  "model": "cp/claude-opus-4-7",
  "api_key_env": "RALPH_API_KEY",
  ...
}
```

After this PRD:

```jsonc
"runner": {
  "kind": "openhands-conversation",
  "_kind_options": ["claude-tmux", "python", "openhands-conversation"],
  "_kind_comment": "openhands-conversation = drive the loop through a per-user OpenHands conversation. Works with any LLM the user has an LlmProfile for. Inherits the sandbox + MCP isolation already wired for the PocketHands chat UI.",
  "mcps": { "required": [], "optional": ["sentinel", "obsidian", "mempalace"] },
  "openhands": {
    "base_url": "https://oh.jeltechsolutions.com",
    "_base_url_comment": "Public PocketHands server. Override for local dev.",
    "jwt_env": "RALPH_OH_JWT",
    "_jwt_env_comment": "Env var holding the user's 30-day JWT. Required.",
    "profile_name": "default",
    "_profile_name_comment": "User's LlmProfile name. Server falls back to the user's active profile if 'default' or empty.",
    "selected_repository": null,
    "selected_branch": null,
    "_repo_comment": "Both nullable. When null the new runner expects an existing conversation_id (single-loop reuse). When set, a fresh conversation is created with that repo cloned into the sandbox.",
    "conversation_id": null,
    "_conversation_id_comment": "Set by the runner on first iter; reused on subsequent iters. Survives driver restarts via state.json mirroring.",
    "system_message_suffix": null,
    "_system_message_suffix_comment": "Optional per-loop suffix. The runner ALWAYS prepends the exit-marker contract — see §8.3.",
    "poll_interval_sec": 2,
    "idle_timeout_sec": 300,
    "total_timeout_sec": 1800,
    "max_assistant_msg_bytes": 65536,
    "_max_bytes_comment": "Per-event truncation guard. If an assistant message exceeds this we log a warning and truncate before writing to ITER_LOG; the marker grep still works because we only need the LAST 200 lines."
  },
  // existing `python` / `claude-tmux` fields stay untouched so users
  // can flip kind back without losing their config:
  "claude_idle_timeout_sec": 300,
  "claude_total_timeout_sec": 1800,
  "preset": "ai2",
  "endpoint": "...",
  "model": "...",
  "api_key_env": "RALPH_API_KEY"
}
```

### 6.2 `state.json` additions

Add a single new field:

```jsonc
{
  ...,
  "runner_conversation_id": "abc-123-uuid"   // null until first iter
}
```

The supervisor's `_load_loop_state()` already tolerates unknown
fields (it builds a `dict`; readers use `.get(key)`). Adding one is
safe. The driver writes it back via the same `jq` machinery used
for `current_iter` increments today (`_loop_inner.sh` already
contains a `state_set()` helper).

### 6.3 `queue.json` — NO changes

`queue.json` entries already carry `init_args: []` which the
supervisor passes through to `ralph_init.sh` verbatim. The setting
flows like:

```
PocketHands app
  ↓ user picks profile in "Default Ralph Wiggums Loop Model"
  ↓ PUT /api/v1/settings  body {default_ralph_runner_profile: "opus"}
ralph_supervisor.start_loop(...)
  ↓ reads settings.default_ralph_runner_profile
  ↓ passes ['--model-override', 'opus', '--runner-kind', 'openhands-conversation']
  ↓ as init_args to ralph_init.sh
ralph_init.sh
  ↓ writes them into .ralph/config.json runner.kind + runner.openhands.profile_name
  ↓ writes the user's JWT into RALPH_OH_JWT (via env-file)
```

No queue schema change needed.

---

## 7. Phase 2 — Server-side: a new per-user setting

### 7.1 New Settings field

Settings live in upstream OpenHands (not in the overlay) at
`~/.openhands/users/github:<id>/settings.json` — a free-form JSON
blob managed by the inherited `DefaultUserAuth` settings store.
Adding a field is a matter of:

- **Pydantic model**: in
  `.pockethands-patches/v0/openhands/server/settings/` (create the
  dir + a settings extension overlay if not present, OR — preferred
  — patch the existing settings model in the runtime via a small
  overlay file). The new field:

  ```python
  default_ralph_runner_profile: str | None = Field(
      default=None,
      description=(
          "Name of the user's LlmProfile to use as the default model "
          "for new Ralph loops. Null = use the user's active profile. "
          "Surfaced in the PocketHands app as "
          "'Default Ralph Wiggums Loop Model'."
      ),
  )
  ```

  Backwards-compatible — old settings.json files without the field
  load fine (Pydantic default).

### 7.2 Endpoint shape

The Settings endpoint already exists in upstream. Two options:

- **A. Reuse the generic `GET/PUT /api/v1/settings` route** and add
  the new field to the request/response schema. Cleanest; one
  place. Preferred.
- **B. Add a dedicated `GET/PUT
  /api/v1/settings/default-ralph-runner-profile` endpoint** in the
  overlay. More surface area but easier to ship without touching
  the generic settings schema.

**Decision**: prefer A. If upstream's settings schema is locked
(rare, but possible), fall back to B. Either way, the wire shape on
write is:

```http
PUT /api/v1/settings
Content-Type: application/json
Authorization: Bearer <jwt>

{ "default_ralph_runner_profile": "opus" | null }
```

And on read:

```http
GET /api/v1/settings
→ 200 { ..., "default_ralph_runner_profile": "opus" | null }
```

### 7.3 Server changes for `ralph_supervisor.start_loop()`

`.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`
currently accepts `model_override: str | None` and passes it via
`--model-override`. Extend:

1. If no `model_override` is supplied by the caller, **read
   `settings.default_ralph_runner_profile`** for the JWT's user and
   use that. Falls through to `None` (script default) only if both
   are null.
2. Additionally pass `--runner-kind openhands-conversation` to
   `ralph_init.sh` so the resulting config uses the new runner.
   (Today every server-launched loop is `python`; we want a
   sensible default. Power users can still override via init_args.)
3. Mint a Ralph-scoped JWT (or reuse the inbound one — TBD per
   security review) and write it to `RALPH_OH_JWT` in the loop's
   env-file. **Important**: don't echo the JWT to logs.

### 7.4 Permissions

The user must have the `ralph:start` permission they already need
to start ANY loop. No new permission required. The
`default_ralph_runner_profile` setting is per-user; the JWT auth
already scopes reads/writes correctly.

### 7.5 Sentinel cross-check

When the user toggles the setting in the app, the server-side write
goes through the existing settings hash-validate path. No
additional Sentinel work needed (Sentinel reviews the diff at PR
time, not at runtime).

### 7.6 Flutter UI

Add a single tile to `llm_profiles_screen.dart`, immediately above
the existing list. Approximate widget tree:

```dart
// inside the Scaffold body, just after the AppBar...
SettingsTile(
  key: const ValueKey('default-ralph-runner-profile'),
  leading: const Icon(Icons.smart_toy_outlined),
  title: const Text('Default Ralph Wiggums Loop Model'),
  subtitle: Text(
    _activeRalphProfile == null
      ? 'Not set — Ralph will use your active profile'
      : 'Currently: $_activeRalphProfile',
  ),
  onTap: () => _pickRalphProfile(context, ref),
  trailing: const Icon(Icons.chevron_right),
),
const Divider(),
// ... then the existing profile list
```

The `_pickRalphProfile` bottom-sheet shows every profile the user
has (sourced from the same `ProfilesService.list()` call), with
the current selection marked, plus a "Use my active profile" row
at the top (sets the setting to `null`).

When the user picks, call:

```dart
await ref.read(settingsServiceProvider).updateField(
  'default_ralph_runner_profile',
  selectedProfileName,
);
```

The `settingsServiceProvider` is new; it wraps `PUT /api/v1/settings`
with a partial-update semantic (server merges by field). If the
upstream settings endpoint doesn't support partial PUT, the service
must `GET` the full document first, splice the field, and `PUT`
back. (Server-side option B avoids this entirely by giving us a
single-field endpoint.)

### 7.7 Visibility for the new feature

In Settings hub, add a small badge "New" next to "LLM Profiles"
for users whose settings.json doesn't yet contain
`default_ralph_runner_profile`. Disappears once they've set it
(or dismissed). Optional polish; can skip in v1.

---

## 8. Phase 3 — The new runner script

### 8.1 Filename + location

`ralph_runner_openhands.sh` — same dir as `ralph_runner_claude.sh`
and `ralph_runner.py`. Mac side:
`/Users/bigsms/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh`.
WSL side: wherever `ralph_supervisor.py` resolves the scripts dir
(today, sym-linked / copied at deploy time — follow the existing
deploy convention; do NOT invent a new one).

Permissions: `chmod +x`. Same as the other two runners.

### 8.2 CLI contract (exactly the same as the other runners)

```
ralph_runner_openhands.sh \
  --prompt-file <path>              # required
  --workspace   <path>              # required (project root)
  --idle-timeout-sec <int>          # required, watchdog
  --total-timeout-sec <int>         # required, hard ceiling
  [--verbose]                       # optional, echo events live
  [--config <path>]                 # optional, defaults to <workspace>/.ralph/config.json
```

No other flags. Anything model-specific lives in
`config.json:runner.openhands`. This keeps the dispatch in
`_loop_inner.sh` identical between runners (a few flag swaps).

### 8.3 The system-message-suffix the runner ALWAYS prepends

The OH agent doesn't natively know about Ralph's exit-marker
contract. The runner injects it on conversation creation:

```
You are running inside a Ralph autonomous loop iter on behalf of
the user. The user's task for this iter is in the user message
below. When you have finished THIS iter (whether successful or
not), your FINAL assistant message MUST end with exactly one of
these tokens on its own last line:

  RALPH_ITER_OK         — the iter completed its task successfully
  RALPH_ITER_FAIL       — the iter could not complete its task
  RALPH_QUESTION        — you need a human to answer something before
                          you can proceed (write the question above
                          the marker)
  RALPH_ALL_DONE        — the entire PRD's tracker is complete; stop
                          the loop
  RALPH_WRONG_BRANCH    — the workspace is on an unexpected git
                          branch; do not modify anything else
  RALPH_BLOCKED         — you've hit something that needs human
                          attention but isn't a question (e.g. an
                          MCP outage)

Do NOT emit any of these tokens until you are completely done with
the iter. Do NOT explain the contract — just emit the right token
when finished.
```

This is appended **after** any user-supplied
`runner.openhands.system_message_suffix`. The runner enforces it
verbatim; if a user-supplied suffix tries to redefine the
contract, the runner's suffix wins (it's appended last).

### 8.4 Execution flow (concrete, step-by-step)

```bash
# pseudo-code; the real script must be defensive on every curl

# 1) Parse args (use the same getopts pattern the other runners use).

# 2) Read config.
cfg="$workspace/.ralph/config.json"
base="$(jq -r '.runner.openhands.base_url // empty' "$cfg")"
prof="$(jq -r '.runner.openhands.profile_name // empty' "$cfg")"
repo="$(jq -r '.runner.openhands.selected_repository // empty' "$cfg")"
branch="$(jq -r '.runner.openhands.selected_branch // empty' "$cfg")"
conv_id="$(jq -r '.runner.openhands.conversation_id // empty' "$cfg")"
poll="$(jq -r '.runner.openhands.poll_interval_sec // 2' "$cfg")"
jwt_env="$(jq -r '.runner.openhands.jwt_env // "RALPH_OH_JWT"' "$cfg")"
jwt="${!jwt_env:-}"
[[ -z "$jwt" ]] && { echo "RALPH_BLOCKED: $jwt_env not set"; exit 0; }

prompt="$(cat "$prompt_file")"
prompt_hash="$(printf '%s' "$prompt" | sha256sum | cut -c1-12)"

# 3) Build the system_message_suffix (user suffix + runner's
#    marker-contract suffix; see §8.3).

# 4) Create-or-resume conversation.
if [[ -z "$conv_id" || "$conv_id" == "null" ]]; then
  # First iter — create fresh.
  payload=$(jq -n \
    --arg repo "$repo" --arg branch "$branch" \
    --arg model "$prof" --arg sys "$full_system_suffix" \
    --arg title "Ralph loop: $(basename "$workspace")" \
    --arg text "$prompt" \
    '{
       selected_repository: ($repo // null),
       selected_branch:     ($branch // null),
       git_provider:        "github",
       llm_model:           ($model // null),
       system_message_suffix: ($sys // null),
       title: $title,
       initial_message: {
         role: "user",
         content: [{type:"text", text:$text}]
       },
       trigger: "user"
     }')
  resp=$(curl -sS -m 60 -X POST "$base/api/v1/app-conversations" \
    -H "Authorization: Bearer $jwt" \
    -H "Content-Type: application/json" \
    -d "$payload") || { echo "RALPH_API_OFFLINE: curl failed"; exit 0; }
  conv_id=$(echo "$resp" | jq -r '.id // empty')
  [[ -z "$conv_id" ]] && { echo "RALPH_BLOCKED: no conversation_id in create response: $resp"; exit 0; }
  # Persist back into config + state.
  tmp=$(mktemp)
  jq --arg id "$conv_id" '.runner.openhands.conversation_id = $id' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
  # state.json:
  state="$workspace/.ralph/state.json"
  tmp=$(mktemp)
  jq --arg id "$conv_id" '.runner_conversation_id = $id' "$state" > "$tmp" && mv "$tmp" "$state"
else
  # Subsequent iter — send a user-turn.
  payload=$(jq -n --arg text "$prompt" \
    '{ role:"user", content:[{type:"text",text:$text}], run:true }')
  resp=$(curl -sS -m 60 -X POST "$base/api/v1/app-conversations/$conv_id/send-message" \
    -H "Authorization: Bearer $jwt" \
    -H "Content-Type: application/json" \
    -d "$payload") || { echo "RALPH_API_OFFLINE: send-message curl failed"; exit 0; }
fi

# 5) Poll for assistant events.
start_ts=$(date +%s)
last_event_iso=$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)
idle_at=$(date +%s)
marker_re='^(RALPH_(ITER_OK|ITER_FAIL|QUESTION|ALL_DONE|WRONG_BRANCH|BLOCKED))$'
while :; do
  now=$(date +%s)
  if (( now - start_ts > total_timeout )); then
    echo "RALPH_BLOCKED: total timeout"; exit 0
  fi
  if (( now - idle_at > idle_timeout )); then
    echo "RALPH_BLOCKED: idle timeout"; exit 0
  fi
  events=$(curl -sS -m 30 \
    "$base/api/v1/conversation/$conv_id/events/search?sort_order=TIMESTAMP&limit=100&timestamp__gte=$last_event_iso" \
    -H "Authorization: Bearer $jwt") \
    || { echo "RALPH_API_OFFLINE: events poll failed"; sleep "$poll"; continue; }
  # Parse out assistant message bodies and any agent_state events.
  count=$(echo "$events" | jq '.events | length // 0' 2>/dev/null || echo 0)
  if [[ "$count" -gt 0 ]]; then
    idle_at=$(date +%s)
    # Stream each new assistant text body to stdout.
    echo "$events" | jq -r '.events[] | select(.event_type=="message" and .role=="assistant") | .content[]? | select(.type=="text") | .text'
    # Capture the latest timestamp for the next cursor (server is
    # authoritative; do not derive from local clock).
    last_event_iso=$(echo "$events" | jq -r '[.events[].timestamp] | max // empty')
    # Watch for agent_state errors → classify as offline.
    if echo "$events" | jq -e '.events[] | select(.event_type=="agent_state" and .state=="error")' >/dev/null 2>&1; then
      echo "RALPH_API_OFFLINE: agent_state=error"; exit 0
    fi
    if echo "$events" | jq -e '.events[] | select(.event_type=="sandbox" and .status=="error")' >/dev/null 2>&1; then
      echo "RALPH_API_OFFLINE: sandbox=error"; exit 0
    fi
    # Did the last assistant message end with a marker?
    last_line=$(echo "$events" | jq -r '[.events[] | select(.event_type=="message" and .role=="assistant") | .content[]? | select(.type=="text") | .text] | last // empty' | awk 'NF{ln=$0} END{print ln}')
    if [[ "$last_line" =~ $marker_re ]]; then
      echo "$last_line"
      exit 0
    fi
  fi
  sleep "$poll"
done
```

This is **pseudo-code** — the real implementation has to handle
NDJSON streams, network blips, JWT refresh (out of v1 scope, but a
401 mid-poll must classify as RALPH_BLOCKED with a helpful message
not an infinite retry), and BSD-vs-GNU `date` differences. The
existing runners deal with all of these; copy the helpers.

### 8.5 Why not WebSocket?

The chat client polls REST today (see `events_service.dart:73`).
Adding a WebSocket-only path for Ralph would mean a separate code
path with separate failure modes. v1 polls. v2 can upgrade.

### 8.6 Logging discipline

- Every curl logs `<method> <path> <status> <duration_ms>` to
  stderr (the driver captures into `$ITER_LOG`). No bodies.
- The JWT is NEVER logged. The runner masks it as
  `Authorization: Bearer ***` in any debug echo.
- Assistant message bodies ARE logged to stdout (the driver needs
  them for marker detection). They appear in `iter-NNN/agent.log`.
  That's fine — those files are inside the per-user `.ralph/`
  on the user's machine; never uploaded.

---

## 9. Phase 4 — Oracle path, MCP preflight, dispatch sites, quota detection

### 9.1 Oracle (`ralph_answer_question.sh`)

The oracle is the Q&A sub-runner. When an iter emits
`RALPH_QUESTION`, the driver spawns an oracle invocation to answer
it (or escalate to a human). Today's dispatch (lines 69–94):

```bash
case "$RUNNER_KIND" in
  python)        ralph_runner.py --oracle ... ;;
  claude-tmux)   spawn 'oracle-...' tmux session, send claude ... ;;
esac
```

Extend with a third arm that drives the **same OH conversation
created for the main loop** with an oracle-flavoured user-turn.
The oracle inherits all the main runner's machinery — same JWT,
same conversation_id, same poll loop. The only difference is the
prompt template:

```
You are answering an oracle question raised in iter <N>. The
question is below. Respond with EXACTLY one of:

  RALPH_ORACLE_OK         — you have an authoritative answer; write
                            the answer above the marker
  RALPH_ORACLE_DUPLICATE  — this question was already answered in
                            an earlier iter or the project notes
  RALPH_ORACLE_FAIL       — you cannot answer with confidence;
                            escalate to the human

Question:
<question text>
```

The oracle markers (`RALPH_ORACLE_*`) are in the same `marker_re`
the main runner uses; no code change needed in the runner itself —
just dispatch-site config.

**Important**: if no conversation_id is set yet (very early oracle
on iter 0), the oracle creates the conversation, same as the main
runner. The first iter then resumes that conversation. Side effect:
the agent has seen the oracle Q&A before the first real iter
prompt — that's actually desirable.

### 9.2 Main-loop dispatch (`_loop_inner.sh`)

Add a third arm at lines 350–394:

```bash
openhands-conversation)
  RUNNER_OH="$SCRIPT_DIR/ralph_runner_openhands.sh"
  [[ -x "$RUNNER_OH" ]] || { warn "openhands-conversation runner missing"; ITER_HUNG=1; return; }
  "$RUNNER_OH" \
    --prompt-file "$prompt_file" \
    --workspace "$PROJECT_ROOT" \
    --idle-timeout-sec "$OH_IDLE_TIMEOUT" \
    --total-timeout-sec "$effective_runner_total" \
    --verbose > "$ITER_LOG" 2>&1 &
  agent_pid=$!
  ;;
```

`OH_IDLE_TIMEOUT` and `OH_TOTAL_TIMEOUT` are pulled from
`runner.openhands.idle_timeout_sec` / `total_timeout_sec` at the
top of `run_one_iter()` — mirror the `CLAUDE_*` reads already
there.

### 9.3 Pre-flight (`ralph_run.sh`)

Lines 159–190 today check `command -v claude` for `claude-tmux`
and Python interpreter for `python`. Add:

```bash
openhands-conversation)
  command -v curl >/dev/null || die "curl required for openhands-conversation runner"
  command -v jq   >/dev/null || die "jq required for openhands-conversation runner"
  # JWT presence check.
  jwt_env=$(jq -r '.runner.openhands.jwt_env // "RALPH_OH_JWT"' "$cfg")
  [[ -n "${!jwt_env:-}" ]] || die "$jwt_env not set — Ralph cannot authenticate to OpenHands"
  # Quick liveness probe (don't fail the loop if down, just warn).
  base=$(jq -r '.runner.openhands.base_url // empty' "$cfg")
  if ! curl -sS -m 5 -o /dev/null -w '%{http_code}' "$base/api/health" 2>/dev/null | grep -q '^2'; then
    warn "OpenHands at $base does not respond to /api/health — loop will retry every 60s on RALPH_API_OFFLINE"
  fi
  ;;
```

### 9.4 MCP preflight (`ralph_mcp_preflight.sh`)

Currently runs only for `claude-tmux`. For
`openhands-conversation` the MCP set lives in the user's per-user
OpenHands settings (`mcp_config.servers`) — the server-side
container manages it, not the bash driver. So:

- For `openhands-conversation`: **skip MCP preflight entirely**.
- Document that the user is responsible for ensuring required MCPs
  (Sentinel, etc.) are enabled in their OpenHands settings before
  starting a loop. The app's "MCP Servers" screen already shows
  health per MCP.
- Optionally, the new runner can do a one-shot
  `GET /api/v1/settings | jq '.mcp_config.servers'` at startup
  and warn if `sentinel` is missing. Nice-to-have for v1.

### 9.5 Quota / API-offline classification in `_loop_inner.sh`

Today's classifiers (lines 197–280) match Claude-specific strings.
Extend both:

**`_iter_log_indicates_api_offline()`** — add OpenHands error
envelope fingerprints. The new runner already emits
`RALPH_API_OFFLINE: ...` lines on every transient (curl failure,
sandbox down, agent state error). The classifier already greps for
"API Error" — make sure `RALPH_API_OFFLINE:` matches too. Trivial:

```bash
grep -qiE 'FailedToOpenSocket|ConnectionRefused|...|^RALPH_API_OFFLINE:' "$log_file"
```

**`_iter_log_indicates_quota_blocked()`** — provider 429s
propagated through OpenHands typically look like
`LLM provider error: 429 Too Many Requests` or vendor-specific
strings (OpenAI: `"insufficient_quota"`, Anthropic API:
`"rate_limit_error"`, Google: `RESOURCE_EXHAUSTED`). Add these to
the Pass-B keyword set:

```bash
QUOTA_KEYWORDS+='|insufficient_quota|rate_limit_error|RESOURCE_EXHAUSTED|usage limit reached|model_overloaded'
```

Anchor only with the existing `API Error:` / `HTTP/.* 429`
envelope so a chatty agent saying "I worry the quota is exhausted"
in prose doesn't trip the gate.

**False-positive logging**: per the existing convention (the
user's `_loop_inner.sh` change history says: "make sure to log
when this regex hits so we can spot false positives"), every quota
classification logs which fingerprint matched + the surrounding 3
lines to `.ralph/journal.md`. Same hook the existing code uses;
just extend the keyword list.

### 9.6 Retry cadence

Already wired: on `RALPH_API_OFFLINE`, the driver sleeps 60s and
retries the same iter without incrementing the failure counter
(`_loop_inner.sh` ~line 470–520, the
"RALPH_API_OFFLINE retry-forever" block). The new runner emits
`RALPH_API_OFFLINE` for: curl network failures, 5xx from OH, agent
state error, sandbox error, quota matches. All of those should
auto-retry. The retry-forever logic is shared — no changes.

### 9.7 Edge cases

| Edge case | Handling |
|---|---|
| JWT expires mid-loop (30-day TTL) | Runner gets 401 on any curl → exits with `RALPH_BLOCKED: jwt expired`. Driver classifies as BLOCKED (not OFFLINE — retry won't help). User is notified via the existing push channel (PRD §10 of `POCKETHANDS_NAV_OVERHAUL.md`). |
| User changes their default model mid-loop | The running loop is unaffected — `runner.openhands.profile_name` is captured in `.ralph/config.json` at init. New loops pick up the new default. |
| User deletes the profile their loop is using | Server-side `app-conversations/{id}/send-message` returns 4xx ("model not found"). Runner → `RALPH_BLOCKED: profile deleted`. |
| Sandbox is GC'd by OH while loop is paused | Next iter's create-or-resume fails. Runner → `RALPH_BLOCKED: sandbox not found`. Driver does not auto-recreate; human must restart. |
| Conversation exceeds upstream OH's token budget | OH returns a clear error event; runner classifies as `RALPH_BLOCKED: context budget exceeded`. v2 PRD can add auto-compaction. |
| Two emulators / browsers logged into the same user, both start a Ralph loop on the same project | Two distinct `.ralph/` dirs (one per machine). Two distinct OH conversations (each create yields a new id). They run in the SAME user sandbox, which is fine — the sandbox is per-user not per-conversation. They CAN step on each other's files in the sandbox. Out of scope to fix; out of scope to detect. Document as a footgun. |
| User has only `claude-tmux` configured and tries to switch to `openhands-conversation` | The app's profile picker shows their profiles; if they have none with a valid `model` + `base_url`, surface a "Add an LLM profile first" CTA that deep-links to `/settings/llm-profiles`. |

---

## 10. Testing strategy

### 10.1 Bash unit tests (new)

Create `tests/scripts/test_ralph_runner_openhands.sh` (bats or
plain bash with a tiny assert helper — pick whatever the repo
already uses; if none, plain bash). Cover:

- **T-B1** Marker grep: an assistant message body whose LAST line
  is `RALPH_ITER_OK` (with no trailing whitespace) is detected; one
  with `RALPH_ITER_OK` followed by extra prose is NOT detected
  (the contract says: marker on its OWN line as the last line).
- **T-B2** JWT-missing pre-flight: `RALPH_OH_JWT` unset → script
  emits `RALPH_BLOCKED: RALPH_OH_JWT not set` on stdout, exits 0.
- **T-B3** Conversation create: feed the script a recorded
  `app-conversations` POST response (fixture JSON) and assert it
  writes the returned `id` back into both `config.json` and
  `state.json` at the right JSON path.
- **T-B4** Conversation resume: with `conversation_id` already in
  config, the script calls `/send-message` and NOT `/app-
  conversations`. Use a curl-stub fixture set.
- **T-B5** Events poll cursor advancement: feed two consecutive
  poll fixtures with overlapping timestamps; assert the second
  poll URL contains the maximum timestamp from the first response.
- **T-B6** Idle timeout: with `--idle-timeout-sec 1` and a stub
  that returns empty events forever, the script exits with
  `RALPH_BLOCKED: idle timeout` within ~2s.
- **T-B7** Sandbox error event: fixture containing
  `{event_type:"sandbox", status:"error"}` → emits
  `RALPH_API_OFFLINE: sandbox=error`.
- **T-B8** 401 from any endpoint → `RALPH_BLOCKED: jwt expired`
  (NOT api offline — retry won't help).

### 10.2 Bash integration test (one)

`tests/scripts/test_ralph_oh_runner_integration.sh` — spins up a
docker-compose fixture (existing test harness) with a fake OH
server that responds to the three endpoints with scripted answers
ending in `RALPH_ITER_OK`. Asserts the loop driver runs end-to-
end and writes `RALPH_ITER_OK` to the iter's `exit_marker.txt`.

### 10.3 Dart widget tests (new)

In `pockethands/test/features/settings/llm_profiles/`:

- **T-D1** The new tile renders with text "Default Ralph Wiggums
  Loop Model".
- **T-D2** Tapping it shows the bottom-sheet with all profiles +
  "Use my active profile" + current selection marked.
- **T-D3** Picking a profile calls
  `settingsService.updateField('default_ralph_runner_profile', X)`
  and re-renders subtitle as `'Currently: X'`.
- **T-D4** Picking "Use my active profile" sets the value to
  `null` and subtitle reads `'Not set — Ralph will use your active
  profile'`.

### 10.4 Dart service test (new)

`pockethands/test/features/settings/settings_service_test.dart` —
verify `updateField()` correctly batches a partial PUT (or does
GET-then-PUT if the server is option B), surfaces 401 as
`SettingsUnauthorized`, surfaces network errors cleanly.

### 10.5 Server-side test

`tests/server/test_default_ralph_runner_profile_setting.py` —
round-trip the field through `GET → PUT → GET` for a user, verify
isolation between two users (Alice sets X, Bob sets Y, Alice still
reads X).

### 10.6 End-to-end smoke (manual — Joseph runs, NOT Ralph)

> Per Joseph's standing E2E policy (2026-05-27): Ralph does NOT install on emulator, does NOT execute multi-step user-journey walkthroughs, does NOT start real Ralph loops against real LLM APIs. Ralph's job is to ship the code + write THIS script for Joseph as a doc deliverable, then mark `[DEFERRED — Joseph runs E2E]` in the tracker.

A short script Joseph runs after Ralph ships this PRD:

1. In emulator, log in as test user A.
2. Go to LLM Profiles, confirm "Default Ralph Wiggums Loop Model"
   tile renders. Pick a profile.
3. Open Active Loops, start a Ralph loop on a small test PRD.
4. Watch the OH conversation appear in the chat list with the
   title "Ralph loop: …".
5. Verify the loop runs N iters and emits `RALPH_ALL_DONE`.
6. Log in as user B in a second emulator. Confirm B cannot see
   A's Ralph conversation in their chat list.

---

## 11. Rollout

### 11.1 Order of operations

1. **Phase 0**: PF1–PF6 pre-flight check. If anything is bit-rotted,
   raise a question.
2. **Phase 1**: Land the config schema additions. PRs in this order:
   - `.ralph/config.json` template + the `_kind_options` doc.
   - Sample config under `pockethands/docs/sample-configs/` for
     copy-paste reference. (Optional but kind.)
3. **Phase 2**: Server-side first (because the Flutter UI depends
   on the endpoint existing):
   - Add `default_ralph_runner_profile` to the Settings model.
   - Wire `start_loop()` to read it.
   - Server-side tests.
4. **Phase 3**: Bash runner script + dispatch arms in all three
   sites + classifier extensions. Bash tests.
5. **Phase 4**: Flutter UI. Dart tests.
6. **Smoke (Ralph)**: `flutter analyze` + `flutter test` + `flutter
   build apk` succeed. **Ralph does NOT run §10.6 on emulator** —
   that's Joseph's job, marked `[DEFERRED — Joseph runs E2E]`.
7. **Docs**: AGENTS.md runner-kind list, README mention,
   any cross-refs in `pockethands/docs/RALPH_*` and
   `POCKETHANDS_LLM_PROFILES_OVERHAUL.md`.

### 11.2 Feature flag / behaviour-flag

Not strictly needed — the new runner kind is opt-in via the
explicit `"openhands-conversation"` value. Existing loops keep
running `claude-tmux` or `python`. If we want extra safety we can
gate the **Flutter UI tile** behind a server feature flag
(`features.default_ralph_runner_profile_picker`) so users only see
it once everything else is wired. Skip if upstream's settings
schema and the endpoint land in the same release.

### 11.3 Backwards compatibility

- Settings files without the new field: load with `None`. No
  migration.
- `.ralph/config.json` files without the `openhands` sub-block:
  load with all-defaults. Loops that don't use the new runner
  never read it.
- Old Mac scripts without the third `case` arm: refuse to start a
  loop with `runner.kind = "openhands-conversation"` (the
  fallback "unknown runner.kind '%s' — defaulting to python"
  branch); document this in upgrade notes.

### 11.4 Per-user isolation acceptance

These claims will be re-verified at smoke time:

- **I1** Two users running Ralph at the same time produce two
  disjoint conversation lists in their respective chat tabs.
- **I2** User A's `~/.openhands/users/github:<A_id>/settings.json`
  has `default_ralph_runner_profile: <A's pick>`; user B's same
  file has B's pick. Neither file is readable by the other JWT.
- **I3** Sandbox containers are per-user; two simultaneous Ralph
  loops for different users hit different containers (verified via
  `oh_mcp_status` + `docker_ps` host-diagnostic).
- **I4** No Ralph artifact for user A (`.ralph/` dir, prompts,
  iter logs) is reachable from user B's authenticated API calls.

---

## 12. Acceptance criteria (must all be true at end of PRD)

- [ ] `flutter analyze` clean (zero new warnings; pre-existing
  warnings unchanged).
- [ ] `flutter test` green across all new tests.
- [ ] Bash unit tests T-B1..T-B8 green.
- [ ] Bash integration test §10.2 green.
- [ ] Server-side tests §10.5 green.
- [ ] `ralph_run.sh --runner-kind openhands-conversation
  --prompt-file <tmp.md>` against a real PocketHands server with a
  real user JWT actually runs an iter and emits a `RALPH_*` marker.
- [ ] Two test users (`alice`, `bob`) can each pick a different
  default model in the app, see it persist across app restarts,
  and start loops that don't interfere.
- [ ] The Flutter app's LLM Profiles screen shows the new
  "Default Ralph Wiggums Loop Model" tile with the exact label
  string (case + wording matters — the user specifically named it).
- [ ] AGENTS.md mentions the third runner kind in the runner-list
  section.
- [ ] No `claude` binary, no tmux, and no Anthropic credentials
  are needed to run a `openhands-conversation` loop end-to-end.
- [ ] Sentinel review on the final diff: PASS (any findings
  addressed or recorded as `false_positive` / `wont_fix` with
  reasons).

---

## 13. File map (where everything lands)

### Mac-side scripts (NEW)
- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh`
- `tests/scripts/test_ralph_runner_openhands.sh`
- `tests/scripts/test_ralph_oh_runner_integration.sh`

### Mac-side scripts (MODIFIED)
- `/Users/bigsms/.cursor/skills/ralph/scripts/_loop_inner.sh`
  — third `case` arm in `run_one_iter()`; extended classifier
  fingerprints.
- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_answer_question.sh`
  — third `case` arm.
- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_run.sh` — pre-
  flight binary checks for curl + jq + JWT env.
- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_init.sh` —
  accept `--runner-kind` flag, write into config.json.

### WSL-side overlay (MODIFIED)
- `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`
  — read `default_ralph_runner_profile`, pass `--runner-kind`,
  mint/inject `RALPH_OH_JWT`.
- `.pockethands-patches/v0/openhands/server/routes/ralph.py` —
  no schema change; existing `model_override` + `init_args` cover
  this PRD's needs.
- `.pockethands-patches/v0/openhands/server/settings/` (new dir if
  needed) — overlay adding `default_ralph_runner_profile` to the
  Settings model, OR a dedicated route. Decide at impl time;
  prefer extending generic Settings.

### Flutter (NEW)
- `pockethands/lib/features/settings/settings_service.dart` — if
  one doesn't exist; provides `updateField()`.
- `pockethands/test/features/settings/settings_service_test.dart`
- `pockethands/test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart`

### Flutter (MODIFIED)
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`
  — add the new tile near the top.

### Docs (MODIFIED)
- `/Users/bigsms/src/Projects/OpenHandApp/AGENTS.md` — mention
  the third runner kind under "How agents run".
- `pockethands/docs/RALPH_QUEUE_REPOP_BUG_FIX.md` — only if the
  state machine changes (it doesn't, so probably no edit).
- `docs/POCKETHANDS_LLM_PROFILES_OVERHAUL.md` — add cross-ref:
  "the Ralph runner now respects this user setting".

### `.ralph/` state (FORWARD-COMPAT, no schema break)
- `.ralph/config.json` — new `runner.openhands` sub-block on
  loops that use this kind.
- `.ralph/state.json` — new optional `runner_conversation_id`
  field.

---

## 14. Open questions for the implementer (raise as RALPH_QUESTION if blocked)

1. **Q1 — Settings schema location.** Is upstream OpenHands'
   Settings model in a stable enough location that we can extend
   it via overlay? If not, fall back to the dedicated endpoint
   (option B in §7.2). DECISION POINT.
2. **Q2 — JWT scoping for `RALPH_OH_JWT`.** Should the loop reuse
   the user's full 30-day JWT, or should `start_loop()` mint a
   Ralph-scoped short-lived JWT with only the permissions the
   runner needs (conversation create/read/send + settings read)?
   v1 reuses; v2 scopes. Security review may force v2 sooner.
3. **Q3 — Conversation visibility.** Ralph conversations appear in
   the user's chat list (good for visibility) but clutter it. Add
   a `tags: ["ralph"]` and let the chat list filter? Optional.
4. **Q4 — Failure of `selected_repository` clone.** If the OH
   sandbox can't clone the repo (bad creds, repo deleted), the
   create endpoint returns an event stream that ends in failure.
   The runner classifies as `RALPH_BLOCKED: clone failed`. Confirm
   that classification or change.
5. **Q5 — Concurrent loops per user.** Today: each loop spawns its
   own driver; nothing stops a user from running 5 in parallel.
   With the new runner each one is also a separate OH conversation
   inside the SAME sandbox (sandbox is per-user, not per-loop). Is
   that fine? Or do we want one sandbox per loop? v1 says fine;
   document the footgun (§9.7) and revisit if it bites anyone.

---

## 15. Done definition

When this PRD ships, the README sentence "Ralph requires a Claude
Code subscription" no longer reflects reality. Pick any LLM. Pick
any provider. Pick a local Ollama box on your phone's hotspot if
you want. Per-user, isolated, BYOK. That's the ship gate.
