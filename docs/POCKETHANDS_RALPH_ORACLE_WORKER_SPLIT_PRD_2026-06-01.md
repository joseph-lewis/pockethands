---
tags: [project-doc, openhandapp, gocode, ralph, oracle, llm-profiles, isolation, prd]
date: 2026-06-01
status: planned
---

# PocketHands / GoCode — Ralph Oracle/Worker Model Split (PRD)

## 1. Summary

Today a GoCode user picks **one** model for their server-side Ralph loop: the
per-user **"Default Ralph Wiggums Loop Model"** (an `LlmProfile`). Both the
per-iter **worker** (the model that does the actual coding) AND the **oracle**
(the model that answers escalated questions, decides "this task is too big —
split it", and resolves ambiguity) run on that single profile.

This PRD splits that into **two independent per-user model selections**:

1. **Worker profile** — the model each Ralph iteration uses to do the bulk
   coding work. Intended to be the cheap / fast / (optionally local-via-bridge)
   model. This is the existing `default_ralph_runner_profile`, renamed in
   concept but wire-compatible.
2. **Oracle profile** — a (typically stronger, e.g. Opus 4.8 high-thinking)
   model used ONLY when the loop escalates: a hang, repeated failures, a raised
   question, or a scope-fence override request. The oracle has full PRD +
   tracker + journal + guardrails context and the user's accumulated decision
   history, and gives real-time guidance to the cheaper worker.

**Goal:** a GoCode user can run cheap/bulk worker iterations while a strong
oracle oversees and unblocks them — spending the bulk of tokens on the cheap
model and reserving the expensive model for the ~10–20% of moments that need
reasoning. The oracle's self-learning (the per-user confidence engine) is
**unchanged and continues to transfer across oracle-model changes**, because it
is keyed by `user_id`, not by model.

This is the **server-side (WSL OpenHands) sibling** of the Mac-side Homer
oracle/worker split shipped 2026-06-01 (see
`~/.cursor/skills/homer/docs/ORACLE_WORKER_MODEL_SPLIT.md`). The two are
ARCHITECTURALLY DIFFERENT (see §3) and must not be conflated.

## 2. Why now

- **Empirical evidence from real Ralph runs on this repo.** Across the
  Agent-Provisioning v2 run (82 iters, 33 oracle questions) and the
  stream-start-fix run (6 iters, 2 oracle questions), the oracle **never wrote
  code**. Its interventions were always: "this task is too big, split it" (the
  most common), "this is a human-only blocker, defer", or an architectural
  tie-break. That is reasoning + scope-control, not coding throughput — so it
  is wasteful to pay top-model prices for every bulk worker iter when only the
  oracle moments need the strong model.
- **User cost control.** Bulk iters on a cheap/local model + a strong oracle
  consulted 1–5× per job is dramatically cheaper than running everything on the
  strong model, with little quality loss (the hard reasoning still runs on the
  strong model).
- **Trust.** Users hesitant to let a weak model self-certify "task complete"
  gain a strong-model overseer that gates escalations and answers the questions
  the weak model raises.

## 3. Current architecture (ground truth — read before changing)

> All server files live on WSL; the Mac repo holds Flutter + the
> `.pockethands-patches/v0/` overlay only (AGENTS.md rule #1). Cite real paths.

### 3.1 The Ralph worker runner (per-iter)

`.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` drives each iter as a
**user-turn into a per-user OpenHands conversation**:

- `oh_create_conversation` POSTs `/api/v1/app-conversations` with
  `llm_model: <profile_name>` (the WORKER profile), `selected_repository`,
  `system_message_suffix`, and the iter prompt — creating a conversation that
  runs inside the user's **JWT-isolated Docker sandbox**.
- Subsequent iters `oh_send_message` into the SAME conversation_id.
- Auth is the user's `RALPH_OH_JWT` (Bearer). The JWT is NEVER logged
  (PRD-prior §8.6).
- Config lives in `.ralph/config.json` → `runner.openhands.{base_url,
  profile_name, selected_repository, selected_branch, conversation_id,
  poll_interval_sec, jwt_env, system_message_suffix}`.

### 3.2 The supervisor (process manager)

`.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py` →
`RalphSupervisor.start_loop(...)` accepts `model_override`, `runner_kind`
(default `openhands-conversation`), and `oh_jwt`. It writes the PRD, runs
`ralph_init.sh` (passing `--model-override`, `--runner-kind`), folds hang
overrides into `config.json`, and spawns `ralph_run.sh --unlimited` with the
JWT injected via env (`RALPH_OH_JWT`) — never to disk, never logged.

### 3.3 The oracle (escalated-question answerer)

`.cursor/skills/ralph/scripts/ralph_answer_question.sh` is the oracle arm:

- **Phase 4 — per-user confidence engine FIRST.** It calls
  `POST /api/v1/oracle/predict` (with `RALPH_OH_JWT`); if confidence ≥
  `oracle_autoanswer_confidence_threshold` (default 0.85) it auto-writes the
  answer and `POST /api/v1/oracle/record`s it — **zero LLM tokens spent**.
- **Phase 5 — escalation routing** when below threshold (chat / async / both).
- **The LLM-oracle arms** (`oracle_via_openhands` → `ralph_oracle.sh`,
  `oracle_via_claude_tmux`) reuse the WORKER's `runner.openhands.base_url` +
  the same `RALPH_OH_JWT`. **This is the coupling this PRD breaks.**
- The confidence engine's learning is **per-user** (keyed by JWT `sub` →
  `user_id`), stored server-side, and **model-independent** — it survives any
  model swap. (`/oracle/predict` returns `nearest_refs` injected into the LLM
  oracle prompt as `<USER_PAST_DECISIONS>`.)

### 3.4 The per-user setting + Flutter client

`.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py` stores a
single optional string `default_ralph_runner_profile` in the user's
`~/.openhands/users/<user_id>/settings.json` (`agent_settings` blob), with a
path-traversal-guarded `user_id` (`\A[a-z]+:[0-9]+\Z`) and atomic writes. The
Flutter client (`settings_service.dart`, `llm_profiles_screen.dart`) renders it
as the **"Default Ralph Wiggums Loop Model"** tile and reads/writes it via
`PUT /api/v1/settings` (`agent_settings_diff`) / `GET /api/v1/settings`
(top-level surfaced field).

## 4. Design — the two-profile model

### 4.1 Two per-user settings (not one)

Add a SECOND optional string setting alongside the existing one:

| Setting key (`agent_settings`) | Meaning | Default |
|---|---|---|
| `default_ralph_runner_profile` | **Worker** profile name (existing field, unchanged wire shape) | `null` = use the user's active profile |
| `default_ralph_oracle_profile` | **Oracle** profile name (NEW) | `null` = **fall back to the worker profile** (today's behaviour exactly) |

Both are `LlmProfile` NAMES (the same namespace the LLM Profiles tab manages).
Each `LlmProfile` already carries its own `model` + `base_url` + `api_key`
(server-side, per-user) — so selecting a different oracle profile inherently
selects a different model/endpoint/key for the oracle, with NO new credential
plumbing. This is the key reason the WSL design uses *profiles*, not raw
endpoints like Homer does.

### 4.2 Resolution rule (server is the single source of truth)

When the supervisor starts a loop and when the oracle arm runs:

> **Worker model** = `default_ralph_runner_profile` if set, else the user's
> active profile (unchanged).
>
> **Oracle model** = `default_ralph_oracle_profile` if set, else
> `default_ralph_runner_profile` if set, else the user's active profile.

So with NO oracle profile configured, behaviour is byte-for-byte today's. A
configured oracle profile ONLY affects the oracle arm — never the worker iters.

### 4.3 How the oracle uses its own profile

The LLM-oracle arm currently POSTs the oracle prompt into a conversation using
the worker's `base_url` + JWT. The split:

- The oracle's conversation/turn MUST be created with
  `llm_model: <oracle_profile_name>` so OpenHands resolves the oracle profile's
  model + base_url + api_key for that turn — inside the SAME per-user
  JWT-isolated sandbox/identity (isolation unchanged; only the model the turn
  uses changes).
- A dedicated oracle conversation_id is persisted separately
  (`runner.openhands.oracle_conversation_id`) so oracle turns don't pollute the
  worker conversation's transcript and vice-versa.
- The `RALPH_OH_JWT` is the SAME user JWT (the oracle is still *that user's*
  oracle; per-user isolation is by JWT, not by model). The oracle profile only
  changes which LLM the user's own oracle turn talks to.

### 4.4 The oracle's context (so it can give real guidance)

The oracle prompt already receives the PRD + the question + (via the confidence
engine) the user's `<USER_PAST_DECISIONS>`. This PRD additionally ensures the
oracle is handed: the **tracker** (what's done / what's blocked), the last ~30
**journal** entries (what the worker tried + failure modes), and the
**guardrails** lessons — so a strong oracle overseeing a weak worker has the
full picture of everything the worker has done and gotten stuck on. (Most of
this is already composed in `ralph_answer_question.sh`/`ralph_oracle.sh`; the
task is to verify completeness and add the tracker+journal+guardrails slices if
any are missing.)

### 4.5 Self-learning + model-swap transfer (MUST be preserved)

The per-user confidence engine (`/oracle/predict|record`) is keyed by
`user_id`. This PRD MUST NOT change its storage or keying. Concretely:
swapping the oracle profile (Opus → Sonnet → a local-bridge model) MUST leave
the recorded decision history intact and continue to feed `nearest_refs` /
auto-answers. A test MUST assert that records written under oracle-model A are
still returned by `/predict` after the oracle profile is changed to model B.

## 5. Flutter UI (GoCode app)

### 5.1 Split the "Default Ralph Wiggums Loop Model" tile into two

On the LLM Profiles screen (`llm_profiles_screen.dart`), where the single
"Default Ralph Wiggums Loop Model" tile lives today, render TWO picker tiles in
a "Ralph loop models" group:

- **Worker model** (label: "Ralph worker model") — bound to
  `default_ralph_runner_profile` (existing field; just relabel + regroup).
- **Oracle model** (label: "Ralph oracle model (overseer)") — bound to the new
  `default_ralph_oracle_profile`. Subtitle: "Answers the loop's escalated
  questions and decides when a task is too big. Leave as 'Same as worker' to
  reuse the worker model." Picker options = the user's profiles + a top
  "Same as worker" entry that writes `null`.

Both pickers list the same `LlmProfile` set (reuse the existing
profiles provider). Selecting a profile writes its NAME; "Same as worker"
writes `null`.

### 5.2 Settings service

`settings_service.dart`:
- Parse `default_ralph_oracle_profile` from `GET /settings` with the SAME
  forgiving normalization as `default_ralph_runner_profile` (non-empty trimmed
  string wins; else `null`).
- Add an `updateField`-style writer that PUTs
  `{ agent_settings_diff: { default_ralph_oracle_profile: <name|null> } }`.
- Expose both fields on the `UserSettings` model.

### 5.3 Copy / education

Add a one-line helper under the group explaining the cost model: "Tip: pick a
cheap/fast worker and a stronger oracle. The oracle only runs when the loop gets
stuck, so it costs little but improves decisions a lot." (Mirrors the Homer doc
rationale.)

## 6. Non-goals

- **No change to per-user isolation.** Worker + oracle both run under the same
  user's JWT + Docker sandbox. Two users NEVER share a sandbox, profile, or
  oracle history (AGENTS.md rule #3). This PRD adds a model-selection knob, not
  a new isolation surface.
- **No change to the confidence engine's storage/keying** (§4.5). Learning
  stays per-user + model-independent.
- **No new runner kind.** Still `openhands-conversation` (default) /
  `claude-tmux` / `python`. The split is orthogonal to runner kind.
- **No raw-endpoint entry for Ralph** (that's Homer's model). Ralph selects by
  `LlmProfile` name; the profile carries the endpoint/key.
- **No auto-migration of existing loops.** Running loops keep their current
  single-model behaviour until restarted; the oracle profile applies to new
  loops + the next oracle call that reads settings.

## 7. Hard isolation + safety requirements (non-negotiable)

1. `default_ralph_oracle_profile` is stored in the SAME per-user
   `settings.json` under `agent_settings`, with the SAME path-traversal guard
   (`\A[a-z]+:[0-9]+\Z`) and atomic write as `default_ralph_runner_profile`.
   Reuse `ralph_runner_profile.py`'s helpers — add a parallel
   `read_user_oracle_profile` / `write_user_oracle_profile` (or generalize the
   accessor to take a FIELD name) rather than duplicating the path logic.
2. The oracle JWT is the user's own JWT — never another user's, never a service
   token. NEVER logged (reuse the existing JWT-redaction discipline).
3. A user MUST NOT be able to select another user's profile (the profiles list
   is already per-user-namespaced server-side; the picker only shows the
   caller's own).
4. The oracle profile name, like the worker, is validated as an existing
   profile at loop-start; an unknown/deleted profile falls back per §4.2 (never
   crashes the loop).

## 8. Tasks (each independently verifiable)

> Ordered so pure-logic + unit-test tasks (runnable unattended) come first, and
> deploy/live-verify (human-credential) tasks come last. Backend Python edits
> happen in `.pockethands-patches/v0/...`; verify with `python3 -m py_compile`
> + the patch's pytest. NEVER edit backend Python anywhere but the overlay.

- [ ] T1 — Server setting accessor (pure logic + unit tests). In
  `.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py`, add a
  parallel field `default_ralph_oracle_profile` (constant + read/write
  accessors `read_user_oracle_profile`/`write_user_oracle_profile`, or
  generalize the existing accessor to accept a FIELD argument — preferred to
  avoid path-logic duplication). Same normalization, same path-traversal guard,
  same atomic write. **Done when:** new accessors exist, the existing
  `default_ralph_runner_profile` behaviour is unchanged, `python3 -m py_compile`
  passes, and unit tests in
  `.pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py`
  (extend it) cover: set/get oracle profile, blank→null, oracle independent of
  worker, path-traversal rejection.

- [ ] T2 — Surface the field on GET/PUT settings (pure logic + unit tests).
  Ensure `default_ralph_oracle_profile` is (a) accepted in the
  `agent_settings_diff` deep-merge on PUT (preserving siblings) and (b)
  surfaced to the TOP LEVEL of the GET `/settings` response, exactly like the
  worker field. Add the projection to whatever overlay composes the settings
  response. **Done when:** a unit test asserts a PUT
  `{agent_settings_diff:{default_ralph_oracle_profile:"opus"}}` round-trips
  through GET as a top-level `default_ralph_oracle_profile:"opus"`, and a blank
  value reads back null. `py_compile` + pytest pass.

- [ ] T3 — Oracle model resolution in the runner config (bash + shunit/bats or
  the existing `tests/scripts/` harness). In `ralph_init.sh` / the config
  scaffolding, persist `runner.openhands.oracle_profile_name` (resolved per
  §4.2: oracle setting → worker setting → active) and
  `runner.openhands.oracle_conversation_id` (initially null). **Done when:**
  for a config with an oracle profile set, `oracle_profile_name` ≠
  `profile_name`; with none set, they are equal; verified by a script test
  under `.pockethands-patches/v0/tests/scripts/`.

- [ ] T4 — Oracle arm uses the oracle profile (bash). In `ralph_oracle.sh`
  (the openhands-conversation oracle arm) create/resume the oracle turn with
  `llm_model: <oracle_profile_name>` and persist/read
  `oracle_conversation_id` (separate from the worker conversation_id). Keep the
  SAME `RALPH_OH_JWT`. Do NOT change the confidence-engine predict/record
  pre-step in `ralph_answer_question.sh`. **Done when:** a script test (curl
  double via the existing `RALPH_OH_CURL_BIN` seam pattern) asserts the oracle
  POST carries the ORACLE profile in `llm_model` and a distinct conversation
  id, while the worker runner still carries the WORKER profile. `bash -n` clean.

- [ ] T5 — Oracle context completeness (bash + fixture test). Verify the oracle
  prompt includes PRD + question + tracker + last ~30 journal entries +
  guardrails + `<USER_PAST_DECISIONS>`. Add any missing slice in
  `ralph_answer_question.sh`'s prompt composition. **Done when:** a fixture test
  asserts all six context sections are present in the composed `$FULL_PROMPT`
  for a sample question, and the marker contract is unchanged.

- [ ] T6 — Learning-transfer regression test (pytest, server-side). Add a test
  proving the confidence engine is model-independent: record N decisions for a
  user (any oracle model), then assert `/oracle/predict` still returns those
  `nearest_refs` after the user's `default_ralph_oracle_profile` is changed to a
  different model. **Done when:** the test passes and explicitly documents that
  learning is keyed by `user_id`, not model (§4.5).

- [ ] T7 — Flutter settings service (Dart + unit tests). In
  `settings_service.dart` add `default_ralph_oracle_profile` to `UserSettings`
  (parse + forgiving normalize) and an `updateField` writer. **Done when:**
  `flutter analyze` is clean for the file and a unit test (extend
  `test/features/settings/settings_service_test.dart`) covers parse + write +
  null handling, mirroring the worker field's tests.

- [ ] T8 — Flutter UI: two pickers (Dart + widget test). In
  `llm_profiles_screen.dart` split the single Ralph-model tile into "Ralph
  worker model" + "Ralph oracle model (overseer)" with a "Same as worker"
  (null) option on the oracle picker, plus the §5.3 helper copy. **Done when:**
  `flutter analyze` clean, a widget test (extend
  `test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart`)
  asserts both tiles render, the oracle picker offers "Same as worker", and
  selecting a profile writes its name while "Same as worker" writes null.

- [ ] T9 — Supervisor plumbs the oracle profile (pytest, server-side).
  `ralph_supervisor.py` `start_loop` should read both settings for the JWT's
  user and pass them through to `ralph_init.sh` (worker via existing
  `--model-override`; oracle via a new `--oracle-model-override`), defaulting
  per §4.2. **Done when:** `test_ralph_supervisor.py` asserts the init argv
  carries both overrides when both settings are set, only the worker when the
  oracle is null, and the loop never crashes on an unknown oracle profile
  (falls back). `py_compile` + pytest pass.

- [ ] T10 — Docs. Write `pockethands/docs/RALPH_ORACLE_WORKER_SPLIT.md`
  documenting the two-profile model, the resolution rule, the isolation
  guarantees, the learning-transfer property, and the Homer parallel. **Done
  when:** the doc exists and cross-links the Homer doc + this PRD.

- [ ] T11 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod
  access). Rebuild the overlay image per
  `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (new tag, never reuse),
  deploy, and verify on a phone: set worker=cheap profile, oracle=Opus profile,
  start a Ralph loop, force a question, confirm the oracle turn used the Opus
  profile (server logs show the oracle conversation's model) while iters used
  the cheap one, and that a previously-recorded decision still auto-answers
  after the oracle profile change. **Done when:** image deployed + running, the
  two-model behaviour verified live, learning-transfer confirmed, report saved
  to `docs/test-reports/`. If prod access/JWT is unavailable unattended, raise a
  `user_blocking` question and DEFER (per the standing OAuth/credential rule).

## 9. Acceptance criteria

- A GoCode user can independently select a worker profile and an oracle profile
  per-user; both isolated by JWT; two users never cross.
- With no oracle profile set, behaviour is identical to today (oracle = worker).
- With an oracle profile set, worker iters use the worker model and oracle
  escalations use the oracle model, verifiable in server logs.
- The per-user confidence-engine learning is unchanged and transfers across
  oracle-model changes (T6 proves it).
- All unit/script/widget tests green; `flutter analyze` clean; backend
  `py_compile` + pytest green. Backend edits confined to
  `.pockethands-patches/v0/`.

## 10. Rollback

The oracle field is additive + optional. To disable: ship a client build that
hides the oracle picker (worker tile unchanged) and/or have the server ignore
`default_ralph_oracle_profile` (resolution falls back to worker = today). No
data migration; no destructive change. The image rollback is the standard
"redeploy previous `:patches-vN` tag" per the runbook.

## 11. Relationship to Homer (Mac)

Homer shipped the analogous split on 2026-06-01 (an `oracle` block with
`endpoint`/`model`/`api_key_env`/`temperature`/`insecure_tls` falling back to
`runner.*`, plus `homer_oracle.sh`). The CONCEPT is identical (cheap worker +
strong oracle; learning transfers across model swaps). The MECHANISM differs:
Homer selects raw endpoints in a local file (single-user Mac loop); GoCode/WSL
Ralph selects per-user `LlmProfile` names resolved inside JWT-isolated Docker
sandboxes (multi-user server). Keep them conceptually in sync; do not copy
Homer's raw-endpoint shape into the server.

---

## 12. Session self-healing (appended 2026-06-01)

> **Context:** Homer's overnight run today exposed a class of silent wasted
> iterations: a worker model kept retrying a build command that was being
> killed by a timeout floor that was too low (300s default), without ever
> succeeding. 94 minutes and 27 iterations were wasted. This section ports
> the four-layer fix Homer received into GoCode's server-side Ralph, adapted
> to the WSL/openhands-conversation architecture.

### 12.1 Problem

The `openhands-conversation` runner drives each Ralph iter as a user turn in
a per-user OpenHands conversation. The sandbox agent runs shell commands;
when a long-running command (e.g. `flutter build`, `gradle assembleDebug`,
a Docker build) takes longer than the agent's internal tool-call timeout, the
agent sees "timed out after N s" and — if not taught otherwise — retries the
SAME command repeatedly, burning the entire iteration budget without
progressing. The current hang watchdog fires on elapsed time, not on whether
the log is actually growing — so a slow-but-productive build can be killed
even while it's making real progress.

### 12.2 The four-layer fix (tasks T12–T17 in tracker)

**Layer 1 — Configurable shell-timeout floor (T12)**
Expose `loop.default_shell_timeout_sec` in `.ralph/config.json` (default
600, was effectively whatever the OpenHands agent's tool default is). Inject
as `RALPH_DEFAULT_SHELL_TIMEOUT_SEC` into the worker environment. The worker
prompt (via the loop_body.md guardrail section) can reference this value.
Add the field to `ralph_init.sh`'s config scaffold so new projects inherit
600s; projects with heavy builds can set 900 by editing one config line.

**Layer 2 — Smart hang-extension / log-growth check (T13)**
The watchdog in `_loop_inner.sh` currently fires purely on elapsed time.
New behaviour: compare `$ITER_LOG` file size at two checkpoints separated by
`HANG_STALL_SEC`. If the log grew → the iter is still productive → extend by
`HANG_TIMEOUT_SEC / 2` and log "iter extended — still productive". Only kill
the iter if the log has been truly silent for `HANG_STALL_SEC`. Cap at 2
extensions so a genuinely hung iter still gets killed eventually.

**Layer 3 — Stall-pattern fingerprints in the oracle prompt (T14)**
Add a `## Detecting stall patterns` section to the oracle prompt in
`ralph_answer_question.sh`, with the same five patterns Homer ships:
1. "timed out after N s" on a build → retry with `timeout_sec: N*2`, the
   command is NOT broken.
2. Same command repeated 3+ times with same failure → different approach;
   "Do NOT run `<cmd>` again without changing approach."
3. Gradle/flutter + timeout → `timeout_sec: 900` minimum; silence during
   compile is NORMAL.
4. "ERROR: command timed out" + build-in-progress phrases → "build was
   working, retry with timeout_sec: 900."
5. Worker reading files for many rounds without a concrete action → pick ONE
   concrete action; be directive.

This section is inserted BEFORE "Decision principles" so it takes priority.

**Layer 4 — Oracle-written guardrail lessons (T15)**
When the oracle diagnoses a systematic stall (layers 3+4), it may emit a
sentinel `RALPH_ORACLE_GUARDRAIL_LESSON:` followed by a guardrail block.
`ralph_answer_question.sh` parses this and appends the lesson to
`.ralph/guardrails.md` atomically. The lesson is included in the oracle
answer file (`oracle_lesson_appended: true`) for the human's morning review.
The key property: the lesson lands in the RUNNING session's memory immediately
— the very next iter reads it without waiting for a human.

**Bonus: Timeout escalation guardrail template (T16)**
`ralph_init.sh` now writes a "Timeout escalation rule" guardrail entry to
every new project's `guardrails.md`: retry once with doubled timeout; if it
times out again, raise RALPH_QUESTION (never retry a 3rd time blindly); 3
identical failures always escalate.

### 12.3 The self-correcting feedback loop

```
Worker tries a build
   → succeeds (new 600s floor gives it room) → ✓
   → "timed out" error
       → log is still growing? → watchdog extends the iter (T13)
       → log truly silent?     → iter killed, oracle called
           → oracle sees stall fingerprint (T14) → prescribes doubled timeout
           → oracle writes lesson to guardrails.md (T15) → NEXT iter reads it
           → worker retries with correct timeout_sec → succeeds
           → no 3rd identical failure ever reached (T16 escalation rule)
```

### 12.4 Scope constraints

- **All shell/bash changes** are in `.cursor/skills/ralph/scripts/` (Mac-side
  helper scripts). No WSL Python changes except the session-healing
  integration test fixtures (`tests/scripts/`).
- The oracle CANNOT write code or make server-side API calls outside of the
  existing `oracle/record` endpoint — it can ONLY write to `.ralph/` files.
- The guardrail lesson sentinel is parsed client-side in
  `ralph_answer_question.sh`. It is NEVER executed — it is only appended as
  plain Markdown to `guardrails.md`. No eval, no shell injection risk.
- The maximum 2 extensions per iter (T13) prevents an infinite loop from
  a log that trickles bytes. After 2 extensions the iter is killed exactly
  as today.

### 12.5 Homer cross-reference

Homer shipped equivalent features in the same session:
- `homer_runner.py` `DEFAULT_SHELL_TIMEOUT_SEC` constant + env var
- `config.json.tmpl` `runner.run_shell_default_timeout_sec`
- `prompts/oracle.md` `## Detecting stall patterns` section
- `scripts/homer_answer_question.sh` guardrail-lesson parser

The Ralph versions adapt these to the bash/WSL architecture but are
conceptually identical. See
`~/.cursor/skills/homer/docs/ORACLE_LEARNING.md` and the Homer oracle.md
for the reference implementations.
