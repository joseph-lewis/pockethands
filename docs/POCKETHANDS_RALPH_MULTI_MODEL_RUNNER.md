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
