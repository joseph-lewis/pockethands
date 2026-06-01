---
tags: [project-doc, openhandapp, gocode, ralph, oracle, oracle-prime, llm-profiles, isolation, prd]
date: 2026-06-02
status: planned
---

# PocketHands / GoCode — Ralph **Oracle Prime** (mid-iteration model takeover) (PRD)

## 1. Summary

This PRD adds a **third model tier** to the server-side (WSL OpenHands) Ralph
loop, on top of the already-shipped **Worker + Oracle** split
(`POCKETHANDS_RALPH_ORACLE_WORKER_SPLIT_PRD_2026-06-01.md`).

The three tiers, after this PRD:

| Tier | When it runs | What it does | Default |
|---|---|---|---|
| **Worker** | Every iteration | Does the bulk coding (cheap/fast model). | = user's active profile |
| **Oracle** | *Between* iterations, on an escalated question / hang | Answers questions & decides "task too big / defer" (advisory; no code). | = Worker |
| **Oracle Prime** | *Mid*-iteration, when the Worker **spirals** (same action 3× in a row) | **Takes over the same conversation** (same sandbox, files, shell, MCP), surgically fixes the blocker, then **hands control back** to the Worker. | = Oracle |

This is the **server-side sibling** of the Mac-side **Homer Oracle Prime**
shipped 2026-06-02 (`~/.cursor/skills/homer/ORACLE_PRIME.md`). The CONCEPT is
identical — *cheap worker does the bulk; a strong model surgically fixes only
the stuck part, then hands back* — but the MECHANISM is architecturally
different and MUST NOT be copied verbatim (see §3).

**Net effect for the user:** clicking into the Ralph models area of LLM Settings
now offers **three** independent picks — Oracle Prime, Oracle, and Worker — each
with a short in-UI description, each independently changeable, **all defaulting
to the user's normal default model** (everything is "same as Worker" until the
user changes it). And the loop self-heals: when the cheap Worker gets stuck and
spirals 3×, Oracle Prime swoops in *inside the same per-user isolated container*,
breaks the blocker, and hands back — no human needed.

## 2. Why now

- **Empirical:** the Worker/Oracle split helps with *escalated questions*, but
  the most expensive failure mode is the Worker **spiralling silently** —
  repeating the same failing action without ever raising a question. The Oracle
  (advisory) can't fix that because the Worker often can't *act* on advice it
  doesn't understand. Homer hit exactly this (2026-06-01 Flutter/Gradle
  engine-hash incident: 40+ rounds, ~90 min wasted on a blocker a strong model
  solves in two steps). Oracle Prime closes the gap by having the strong model
  *do* the stuck part rather than *advise* on it.
- **Cost:** Prime only activates on a spiral (rare), runs a hard-capped number
  of rounds, then hands back to the cheap Worker — so it adds strong-model spend
  only at the exact moments it pays for itself.
- **Trust + autonomy:** users get a frontier-model "rescue" tier that keeps an
  overnight loop moving instead of burning the iteration budget in a loop.

## 3. Architecture mapping — Homer (Mac) → Ralph/OpenHands (WSL server)

> **Read this before writing any code.** Homer and Ralph diverge hard here.
> Copy the *algorithm*, not the *implementation*.

### 3.1 Homer's mechanism (what we are PORTING, not copying)

Homer (`homer_runner.py`) runs a **single in-process Python tool-call loop**.
"Oracle Prime" there is an **in-process model swap**: it changes the
`active_model/endpoint/api_key` used by the next `chat_complete()` call, adds a
`handback` tool, injects a takeover briefing, and on `handback()` (or a
`prime_max_rounds` backstop) swaps back. Same `messages`, same `tools`, same
`mcp_manager` throughout — only the API destination changes.

### 3.2 Ralph/OpenHands' mechanism (what we ACTUALLY build)

Ralph's `openhands-conversation` runner does **NOT** own the tool loop. Each
iteration is a **user-turn into a per-user OpenHands conversation** that runs
inside the user's **JWT-isolated Docker sandbox** on the WSL server. The agent
loop, tools, shell, files, and MCP all live **server-side in the container** —
the Mac-side runner only POSTs the turn and polls events.

The OpenHands-native equivalent of Homer's in-process swap already exists:

> **`POST /api/v1/app-conversations/{conversation_id}/switch_profile`**
> (request body `{ "profile_name": "<name>" }`, see
> `.pockethands-patches/v0/openhands/app_server/app_conversation/app_conversation_models.py::SwitchProfileRequest`
> and the `switch_conversation_profile` handler in `app_conversation_router.py`).

This switches a **running** conversation's LLM to another saved profile —
in-place, same conversation, same sandbox, same tools/files/shell/MCP. That is
*exactly* Homer's "swap the active model but keep everything else" — but done
server-side, natively, inside the isolated container.

**So Oracle Prime on Ralph = spiral-detect on the Mac-side runner → call
`switch_profile(Prime)` → let the SAME conversation run under the Prime profile
for up to N rounds → call `switch_profile(Worker)` to hand back.** No new tool
surface inside the sandbox; no `handback` tool needed (the *runner* decides
handback, driven by event-stream signals, because the runner — not the sandbox
agent — owns the orchestration in this architecture).

### 3.3 Isolation — UNCHANGED and non-negotiable (AGENTS.md rule 3)

- Worker, Oracle, and Oracle Prime **all run under the same user's JWT** and the
  **same per-user Docker sandbox**. Switching profiles changes only *which LLM*
  the user's own conversation talks to — never the identity, never the sandbox,
  never another user's anything.
- Two users NEVER share a sandbox / profile / conversation / spiral-counter.
- The profile names are resolved per-user (the profiles list is already
  per-user-namespaced server-side); a user can only select their OWN profiles.
- The user JWT is the SAME throughout and is NEVER logged (reuse existing
  redaction discipline).

### 3.4 Why `switch_profile`, not "create a Prime conversation"

A separate Prime conversation would NOT share the Worker's files/shell/MCP
state mid-iteration — it would lose the in-progress work. The whole point of
Prime is to continue the SAME conversation from where the Worker got stuck.
`switch_profile` preserves the conversation transcript + sandbox state, so Prime
sees everything the Worker did and the Worker resumes seeing everything Prime
did. (This mirrors Homer keeping the same `messages`/`mcp_manager`.)

## 4. Design — spiral detection, takeover, handback (server-side adaptation)

### 4.1 Who detects the spiral?

In Homer the runner owns the tool loop, so it counts tool signatures directly.
In Ralph the **agent tool loop is inside the sandbox**, and the Mac-side runner
sees it only via the **event stream** it already polls
(`GET /api/v1/conversation/{id}/events/search`, parsed from `.items`). So the
**runner derives the spiral signal from the event stream** it is already
reading every poll — no new server endpoint required for detection.

**Spiral signature (per agent action event):**
- File tools (`str_replace_editor` / read / write / view) → `key = (tool, path)`
- Shell / bash execute → `key = (tool, first 80 chars of the command)`
- Other tools → `key = (tool, stable_arg)` where a stable identifying arg exists;
  otherwise the action is NOT counted (avoid false positives).

If the **same signature** appears `spiral_threshold` (default **3**) agent
action events **in a row** with **no successful state change between them**
(no new file written successfully, no passing command, no new distinct tool),
the runner declares a spiral. Threshold 3 (not 2) so a legitimate
edit-twice-in-a-row never trips it (same rationale as Homer).

> Implementation note: the runner already parses events each poll. Add a small
> rolling-window signature tracker in `ralph_runner_openhands.sh`'s poll loop
> (`oh_poll_loop`). It is pure bash string bookkeeping over events already
> fetched — no extra API calls for detection.

### 4.2 Takeover (the swap)

On a declared spiral, the runner:

1. Calls `POST /api/v1/app-conversations/{conv_id}/switch_profile` with
   `{ "profile_name": "<oracle_prime_profile_name>" }`. (Resolution §4.5.)
2. **Sends a takeover-briefing user-turn** into the SAME conversation
   (`send-message`, `run:true`) telling the now-stronger model: *you are now in
   control of this conversation; the worker was stuck repeating `<signature>`;
   find the REAL root cause (a flag/env/different command — not another identical
   edit); make the fix; verify it; then output the sentinel
   `RALPH_PRIME_HANDBACK: <one-line summary>` when the blocker is resolved.*
3. Records `prime_active=true`, `prime_start_round=<n>`, and **suspends spiral
   detection** while Prime drives (Prime is the *response* to the spiral and may
   legitimately repeat a diagnostic command — same as Homer).

The conversation, sandbox, files, shell, and MCP are all unchanged — only the
profile (hence the model/endpoint/api-key, resolved server-side from the saved
profile) changes for subsequent turns.

### 4.3 Handback (return control)

Prime returns control one of two ways:

- **Explicit (primary):** Prime emits `RALPH_PRIME_HANDBACK: <summary>` in an
  agent message (the runner parses it from the event stream, exactly like it
  parses other RALPH_* sentinels). The runner then:
  1. `switch_profile` back to the **Worker** profile,
  2. sends a **resume-briefing** user-turn for the Worker (what Prime changed +
     the next concrete step),
  3. resets the spiral counter and re-enables detection.
- **Backstop (safety):** if Prime runs `prime_max_rounds` (default **12**) agent
  action rounds without emitting the handback sentinel, the runner FORCE-hands
  back (same `switch_profile(Worker)` + resume briefing). This caps Prime's
  token spend per takeover so a misbehaving Prime can never run unbounded — the
  direct analogue of Homer's `prime_max_rounds`.

After handback the Worker continues the iteration normally; the spiral counter
is reset so it won't instantly re-trigger on the next identical-looking action.

### 4.4 Disabled / fallback behaviour (backward compatible)

- `oracle_prime.enabled = false` (or no Prime profile resolves) → on a spiral
  the runner falls back to the **existing lightweight advisory** (inject a
  "you're spiralling, reconsider your approach" user-turn) — i.e. exactly the
  pre-Prime behaviour. Nothing else changes.
- If `switch_profile` returns an error (e.g. 409 sandbox not RUNNING, 404
  profile) → the runner logs it, falls back to the advisory, and does NOT crash
  the iter. A failed takeover must degrade gracefully, never abort the loop.

### 4.5 Profile resolution / fallbacks

A third per-user `LlmProfile` NAME, stored alongside the worker + oracle fields:

| Setting key (`agent_settings`) | Meaning | Default |
|---|---|---|
| `default_ralph_runner_profile` | Worker profile (existing) | null = active profile |
| `default_ralph_oracle_profile` | Oracle profile (existing) | null = Worker |
| `default_ralph_oracle_prime_profile` | **Oracle Prime profile (NEW)** | null = **Oracle** (which itself falls back to Worker) |

> **Oracle Prime model** = `default_ralph_oracle_prime_profile` if set, else
> `default_ralph_oracle_profile` if set, else `default_ralph_runner_profile` if
> set, else the user's active profile.

So with NOTHING configured, all three tiers are the user's single default model
— **"all default by default"** exactly as requested — and Prime simply takes
over with the same model (still useful: it gets a fresh, focused takeover
briefing and a clean rounds budget). A user who wants real escalation sets Prime
to a stronger model (e.g. Opus 4.8). Each tier is independently selectable.

## 5. Flutter UI (GoCode app) — the three-picker "Ralph loop models" group

On `llm_profiles_screen.dart`, the existing "Ralph loop models" group currently
renders TWO tiles (Worker + Oracle). Add a THIRD tile so the group reads, top to
bottom (strongest/last-resort first is fine, but keep Worker visually primary):

1. **Worker model** — `default_ralph_runner_profile`
   Subtitle (short): *"Does the everyday coding in each loop step. Pick a
   fast/cheap model — this runs the most."*
2. **Oracle model (overseer)** — `default_ralph_oracle_profile`
   Subtitle: *"Answers the loop's tough questions and decides when a task is too
   big. Runs occasionally between steps. 'Same as Worker' to reuse it."*
3. **Oracle Prime model (rescuer)** — `default_ralph_oracle_prime_profile` (NEW)
   Subtitle: *"Steps in only when the Worker gets stuck repeating itself — takes
   over, fixes the blocker, then hands back. Rare but powerful; pick your
   strongest model. 'Same as Oracle' to reuse it."*

**UX rules (keep it clean, not clunky):**
- All three pickers list the SAME per-user `LlmProfile` set (reuse the existing
  profiles provider).
- Worker picker top option: "Use my default model" (writes null).
- Oracle picker top option: "Same as Worker" (writes null).
- Oracle Prime picker top option: "Same as Oracle" (writes null).
- One short helper line under the group (NOT three): *"Tip: a cheap Worker does
  the bulk; Oracle and Oracle Prime only kick in when needed, so they cost
  little but keep the loop unstuck."*
- Each tile shows the resolved model as a small caption when set to a real
  profile, and a muted "(inherits …)" caption when null — so the user can see
  the effective model without opening the picker. Keep captions one line.

### 5.1 Settings service (`settings_service.dart`)

- Add `default_ralph_oracle_prime_profile` to `UserSettings` (parse + the SAME
  forgiving normalize as the other two: non-empty trimmed string wins, else
  null).
- Add an `updateField`-style writer that PUTs
  `{ agent_settings_diff: { default_ralph_oracle_prime_profile: <name|null> } }`.
- Expose the field on the `UserSettings` model alongside worker + oracle.

## 6. Config (server-side runner) — the `oracle_prime` block

In `.ralph/config.json` `runner.openhands` (and the template
`.cursor/skills/ralph/templates/config.json.tmpl`), add:

```jsonc
"oracle_prime": {
  "enabled": true,
  "spiral_threshold": 3,        // identical agent-action rounds before takeover (min 2)
  "prime_max_rounds": 12,       // hard cap on Prime rounds per takeover (force-handback)
  "profile_name": null          // resolved per §4.5: prime → oracle → worker → active
}
```

- `profile_name` is persisted by `ralph_init.sh` from the resolved value (§4.5)
  the same way `oracle_profile_name` already is.
- `oracle_prime_conversation_id` is NOT a separate id — Prime drives the SAME
  worker conversation (that is the whole point), so there is no new conversation
  id to persist. The runner tracks `prime_active` / `prime_start_round` in memory
  for the duration of an iter only.

## 7. Hard isolation + safety requirements (non-negotiable)

1. `default_ralph_oracle_prime_profile` is stored in the SAME per-user
   `settings.json` under `agent_settings`, reusing the EXISTING generic
   `_read_user_profile_field` / `_write_user_profile_field` plumbing in
   `ralph_runner_profile.py` (add a `PRIME_FIELD` constant + thin
   `read_user_oracle_prime_profile` / `write_user_oracle_prime_profile`
   wrappers — do NOT duplicate path/normalize/atomic-write logic). Same
   path-traversal guard (`\A[a-z]+:[0-9]+\Z`), same atomic write.
2. Worker / Oracle / Prime fields are mutually independent — writing one never
   clobbers the others (the existing `set_profile_in_settings` already guarantees
   this; a test must assert all THREE coexist).
3. The takeover JWT is the user's own JWT — never another user's, never a
   service token. NEVER logged.
4. A user can only select their OWN profiles (per-user-namespaced; picker shows
   only the caller's profiles).
5. Prime profile, like the others, is validated at use; an unknown/deleted Prime
   profile falls back per §4.5 and NEVER crashes the loop (degrade to advisory if
   nothing resolves).
6. `prime_max_rounds` is a HARD cap — Prime can never run unbounded. A failed or
   erroring `switch_profile` degrades to the advisory, never aborts the iter.
7. Spiral detection state is per-conversation (hence per-user, per-loop) and
   lives only in the runner process for the active iter — never shared, never
   persisted across users.

## 8. Tasks (each independently verifiable)

> Pure-logic + unit/script-test tasks (runnable unattended) first; deploy /
> live-verify (human-credential) last. Backend Python edits happen ONLY in
> `.pockethands-patches/v0/...` (AGENTS.md rule 1); verify with
> `python3 -m py_compile` + the patch's pytest. Bash changes in
> `.cursor/skills/ralph/scripts/`. NEVER edit backend Python on the Mac outside
> the overlay.

- [ ] T1 — Server setting accessor (pure logic + unit tests). In
  `.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py` add a
  `PRIME_FIELD = "default_ralph_oracle_prime_profile"` constant + thin
  `read_user_oracle_prime_profile` / `write_user_oracle_prime_profile` wrappers
  delegating to the EXISTING generic `_read_user_profile_field` /
  `_write_user_profile_field`. Extend `project_ralph_profiles_get_response` to
  surface the prime field too. **Done when:** new accessors exist, worker/oracle
  unchanged, `py_compile` passes, and
  `tests/settings/test_default_ralph_runner_profile_setting.py` is extended to
  cover: set/get prime, blank→null, prime independent of worker AND oracle
  (all three coexist), path-traversal rejection.

- [ ] T2 — Surface prime on GET/PUT settings (pure logic + unit tests). Ensure
  `default_ralph_oracle_prime_profile` is accepted in the `agent_settings_diff`
  deep-merge on PUT (preserving siblings) and surfaced to the TOP LEVEL of GET
  `/settings`. **Done when:** a unit test asserts PUT
  `{agent_settings_diff:{default_ralph_oracle_prime_profile:"opus"}}` round-trips
  through GET as top-level `default_ralph_oracle_prime_profile:"opus"`, blank
  reads back null, and worker+oracle values are untouched. `py_compile`+pytest.

- [ ] T3 — Prime resolution in runner config (script test). In `ralph_init.sh` /
  config scaffold, persist `runner.openhands.oracle_prime` block
  (`enabled`/`spiral_threshold`/`prime_max_rounds`/`profile_name`), resolving
  `profile_name` per §4.5 (prime → oracle → worker → active). **Done when:** a
  script test under `.pockethands-patches/v0/tests/scripts/` asserts: with a
  prime profile set, `oracle_prime.profile_name` = it; with only oracle set,
  prime resolves to oracle; with nothing, prime resolves to worker/active.

- [ ] T4 — Spiral detection in the poll loop (bash + script test). In
  `ralph_runner_openhands.sh` `oh_poll_loop`, add the rolling signature tracker
  (§4.1) over events already fetched. Emit an internal "spiral declared" signal
  at `spiral_threshold`. **Done when:** a script test feeds a synthetic event
  sequence (3 identical `(tool,key)` action events) via the existing
  `RALPH_OH_CURL_BIN`/fixture seam and asserts a spiral is declared at the 3rd,
  but NOT for 2-in-a-row nor for 3 with a distinct action interleaved. `bash -n`.

- [ ] T5 — Takeover + handback via `switch_profile` (bash + script test). On a
  declared spiral with `oracle_prime.enabled` and a resolved prime profile: call
  `switch_profile(prime)`, send the takeover briefing, suspend detection; on
  parsing `RALPH_PRIME_HANDBACK:` OR hitting `prime_max_rounds`, call
  `switch_profile(worker)`, send the resume briefing, reset the counter. **Done
  when:** a script test (curl double) asserts the takeover POST carries the PRIME
  profile, the handback POST carries the WORKER profile, the briefings are sent
  in order, and the max-rounds backstop fires a forced handback. Errors from
  `switch_profile` degrade to the advisory (asserted). `bash -n` clean.

- [ ] T6 — Disabled / fallback parity (script test). With
  `oracle_prime.enabled=false` OR no prime profile resolvable, a spiral injects
  the EXISTING advisory and NEVER calls `switch_profile`. **Done when:** a script
  test asserts zero `switch_profile` calls and the advisory user-turn is sent —
  byte-for-byte the pre-Prime behaviour.

- [ ] T7 — Flutter settings service (Dart + unit tests). Add
  `default_ralph_oracle_prime_profile` to `UserSettings` (parse + normalize) and
  an `updateField` writer. **Done when:** `flutter analyze` clean for the file
  and a unit test (extend `test/features/settings/settings_service_test.dart`)
  covers parse + write + null, mirroring worker/oracle.

- [ ] T8 — Flutter UI: third picker (Dart + widget test). In
  `llm_profiles_screen.dart` add the "Oracle Prime model (rescuer)" tile with a
  "Same as Oracle" (null) top option + the §5 subtitle and the single group
  helper line; show the resolved/inherited caption per tile. **Done when:**
  `flutter analyze` clean; a widget test (extend
  `test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart`
  or add a sibling) asserts all THREE tiles render, the prime picker offers
  "Same as Oracle", selecting a profile writes its name, "Same as Oracle" writes
  null, and the three pickers are independent.

- [ ] T9 — Supervisor plumbs the prime profile (pytest, server-side).
  `ralph_supervisor.py::start_loop` reads all THREE settings for the JWT's user
  and passes the prime through to `ralph_init.sh` (new
  `--oracle-prime-model-override`), defaulting per §4.5. **Done when:**
  `test_ralph_supervisor.py` asserts the init argv carries all three overrides
  when all set, falls back correctly when prime/oracle are null, and never
  crashes on an unknown prime profile (falls back). `py_compile`+pytest.

- [ ] T10 — Guardrails: tell the Worker it'll be rescued (bash + template). In
  `ralph_init.sh`'s guardrail scaffold, add a short "Oracle Prime will take over
  if you spiral 3× — when you see a takeover/resume briefing, follow it" note so
  the Worker cooperates with handback. **Done when:** new projects' `guardrails.md`
  contains the note; an existing-project run picks it up on next iter.

- [ ] T11 — Docs. Write `pockethands/docs/RALPH_ORACLE_PRIME.md` documenting the
  three-tier model, `switch_profile` mechanism, spiral detection, handback +
  backstop, resolution/fallbacks, isolation guarantees, and the Homer parallel.
  Cross-link the Homer `ORACLE_PRIME.md`, the Oracle/Worker split doc, and this
  PRD. **Done when:** the doc exists and cross-links all three.

- [ ] T12 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod
  access). Rebuild the overlay image per
  `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (new tag, never reuse),
  deploy, restart. On a phone: set Worker=cheap, Oracle=mid, Oracle Prime=Opus.
  Start a Ralph loop on a task crafted to make the cheap Worker spiral (e.g. a
  blocker whose real fix is a CLI flag, not a file edit). **Verify via server
  logs:** the conversation runs under the Worker profile, then after 3 identical
  actions a `switch_profile` to the Prime profile fires mid-iteration, Prime
  resolves the blocker and emits `RALPH_PRIME_HANDBACK:`, a `switch_profile` back
  to Worker fires, and the loop continues — all inside the SAME conversation /
  the SAME per-user sandbox. Confirm a second user's loop is entirely unaffected
  (no shared spiral state / sandbox). **Done when:** image deployed + running,
  the takeover→handback cycle verified live in one user's isolated container,
  isolation from a second user confirmed, report saved to `docs/test-reports/`.
  If prod access/JWT is unavailable unattended, raise `user_blocking` and DEFER.

## 9. Acceptance criteria

- LLM Settings shows THREE independent Ralph model pickers (Worker, Oracle,
  Oracle Prime), each with a short clear description, each independently
  changeable, all defaulting to the user's normal default model ("all default by
  default"). Worker→Oracle→Prime fallback chain works (§4.5).
- When the Worker spirals (same action 3× in a row), Oracle Prime takes over the
  SAME conversation via `switch_profile`, fixes the blocker, and hands back to
  the Worker (explicit sentinel OR `prime_max_rounds` backstop), all inside the
  user's isolated container.
- With Prime disabled or unresolvable, a spiral degrades to the existing advisory
  — byte-for-byte pre-Prime behaviour. A failed `switch_profile` never aborts the
  loop.
- Per-user isolation is preserved: Worker/Oracle/Prime all run under the same
  user JWT + sandbox; two users never share a sandbox, profile, conversation, or
  spiral counter.
- All unit/script/widget tests green; `flutter analyze` clean; backend
  `py_compile` + pytest green. Backend edits confined to `.pockethands-patches/v0/`.

## 10. Rollback

The prime field is additive + optional. To disable: ship a client build that
hides the prime picker (worker+oracle tiles unchanged) and/or set
`oracle_prime.enabled=false` server-side (spirals fall back to the advisory =
pre-Prime behaviour). No data migration; standard "redeploy previous
`:patches-vN` tag" image rollback per the runbook.

## 11. Relationship to Homer (Mac)

Homer shipped Oracle Prime on 2026-06-02 (`~/.cursor/skills/homer/ORACLE_PRIME.md`):
an in-process model swap in `homer_runner.py` with a `handback` tool and
`prime_max_rounds` backstop. The CONCEPT is identical (cheap worker does the
bulk; a strong model surgically fixes the stuck part on a spiral-of-3, then hands
back; hard rounds cap). The MECHANISM differs and MUST stay different: Homer
swaps the active endpoint inside its own Python loop (single-user Mac); GoCode/WSL
Ralph calls the OpenHands-native `switch_profile` on a per-user, JWT-isolated
server-side conversation, with the Mac-side runner detecting the spiral from the
event stream and driving handback (the runner, not the sandbox agent, owns
orchestration here). Keep them conceptually in sync; do not copy Homer's
in-process swap or `handback`-tool shape into the server.
