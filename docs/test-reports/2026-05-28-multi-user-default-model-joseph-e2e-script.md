# Joseph E2E runbook — two users (`alice`/`bob`) pick different default Ralph models, persistence + non-interference

> **Status: DEFERRED — Joseph runs E2E.** Ralph cannot perform this step
> unattended: it needs a built app on two emulators/devices, two real GitHub
> OAuth sign-ins, two real per-user LlmProfiles, and two real Ralph loops started
> against real LLMs. Per Joseph's standing E2E policy (PRD §10.6, §11.1 step 6,
> guardrails SEED rule) Ralph's deliverable is THIS runbook + the shipped code;
> the live multi-user run is Joseph's job.
>
> Covers tracker acceptance box:
> *"Two test users (`alice`, `bob`) can each pick a different default model in the
> app, see it persist across app restarts, and start loops that don't interfere."*
>
> This is the **multi-user app-level** companion to
> `2026-05-28-openhands-runner-e2e-joseph-e2e-script.md` (single-user real-server
> runner smoke). That doc deferred this scenario to "its own tracker box /
> runbook" — this is it. Maps to PRD §10.6 steps 1–6 and §11.4 (I1–I4 isolation).

- **Date written:** 2026-05-28
- **PRD:** `.ralph/prd.md` (POCKETHANDS_RALPH_MULTI_MODEL_RUNNER) §10.6, §11.4, §12
- **Author:** Ralph (iter-011) — code shipped iters 002–009
- **Runs on:** two emulators/devices (or two profiles on one device) + Joseph's
  Mac/WSL host where the PocketHands server runs

---

## 0. What this proves

Two distinct users of the same PocketHands deployment can each independently
choose **which LLM Ralph uses for their loops** — via the new
**"Default Ralph Wiggums Loop Model"** tile — and that choice is (a) per-user,
(b) durable across app restarts (server-persisted, not local state), and (c)
fully isolated: neither user's loop, conversation, settings, or sandbox is
visible or mutable by the other. This is the BYOK-per-user ship gate (PRD §15).

The hermetic slices already pass in tests Ralph runs:

- **Per-user setting round-trip + cross-user isolation:**
  `.pockethands-patches/v0/tests/settings/test_default_ralph_runner_profile_setting.py`
  (§10.5 — 25/25; explicitly asserts "Alice sets X, Bob sets Y, Alice still
  reads X" and that the two users' `settings.json` files are distinct paths).
- **The tile renders the exact label + persists/reads via the settings service:**
  `pockethands/test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart`
  (§10.3 T-D1..T-D4 — 17/17 with `settings_service_test.dart`).
- **Loops don't interfere at the runner level:** isolation is inherited from the
  per-user JWT + per-user OpenHands conversation/sandbox the chat path already
  ships (PRD §4.2, §9.7). No Ralph-side shared mutable state crosses users —
  each loop has its own `.ralph/`, its own `conversation_id`, its own sandbox.

This runbook is the **real two-user, real-device, real-loop** upgrade those
tests deliberately cannot do.

---

## 1. Prerequisites (Joseph provides — Ralph cannot)

| Need | Why Ralph can't | How Joseph gets it |
|------|-----------------|--------------------|
| A built PocketHands app on **two** emulators/devices (or two OS-level profiles) | Ralph never installs on emulator / drives ADB (standing E2E policy) | `flutter build apk --debug` then install on both; or two running emulators |
| **Two** GitHub accounts → users `alice` + `bob` | Real OAuth sign-ins; a second account Ralph cannot synthesize | Two GitHub logins Joseph controls |
| A live PocketHands/OpenHands server reachable by both apps | No server in the loop sandbox | The deployed instance, e.g. `https://<your-pockethands-host>` |
| **Two different** configured `LlmProfile`s (one per user, different models) | Real provider keys; per-user server state | e.g. alice → an OpenAI profile, bob → a Gemini/Anthropic/Ollama profile (any two distinct models each user has access to) |
| A small queued test PRD to start a loop on | — | Any tiny scratch PRD with 1–2 trivial tracker boxes |

> **Account hygiene:** use throwaway/test GitHub accounts and throwaway provider
> keys — the keys get persisted into each user's profile on the server. Never
> reuse a production credential for this smoke.

---

## 2. Setup (do once, per user)

For **each** of alice and bob, on their own device/emulator:

1. Launch PocketHands → sign in with GitHub as that user.
2. Settings → **LLM Profiles** → add at least one `LlmProfile` with a model the
   user has access to. Use a **different model for alice vs bob** (the whole
   point of this test). Confirm `apiKeySet == true` (key accepted).

Server-side sanity (Joseph, on the host — optional but proves the isolation
claim concretely). Each user's settings live at a **distinct path**:

```bash
# github:<id> differs per user → two separate files, two separate dirs.
ls -la ~/.openhands/users/                       # expect a dir per github:<id>
jq '.agent_settings.default_ralph_runner_profile' \
   ~/.openhands/users/github:<ALICE_ID>/settings.json   # null until step 3
jq '.agent_settings.default_ralph_runner_profile' \
   ~/.openhands/users/github:<BOB_ID>/settings.json
```

---

## 3. The walkthrough

### Step 1 — alice picks a default Ralph model (AC: tile + write)

On **alice's** device:

- [ ] Settings → **LLM Profiles**. Confirm the tile near the top reads exactly
      **`Default Ralph Wiggums Loop Model`** (case + wording — the user named it).
      Sub-line initially: **`Not set — Ralph will use your active profile`**.
- [ ] Tap the tile → bottom sheet lists **"Use my active profile"** (top) + one
      row per alice's profiles, current selection check-marked.
- [ ] Pick alice's chosen profile (say `gpt-5`). Sheet closes; the tile subtitle
      now reads **`Currently: gpt-5`**.

Server check (Joseph):

```bash
jq '.agent_settings.default_ralph_runner_profile' \
   ~/.openhands/users/github:<ALICE_ID>/settings.json    # → "gpt-5"
```

### Step 2 — bob picks a DIFFERENT default Ralph model (AC: per-user)

On **bob's** device, same flow — pick a **different** profile (say
`gemini-2.5-pro`). Tile subtitle → **`Currently: gemini-2.5-pro`**.

- [ ] **Cross-check (isolation I2):** alice's tile still reads
      `Currently: gpt-5` (unchanged — bob's write didn't touch it). Server:

```bash
jq '.agent_settings.default_ralph_runner_profile' \
   ~/.openhands/users/github:<ALICE_ID>/settings.json    # still "gpt-5"
jq '.agent_settings.default_ralph_runner_profile' \
   ~/.openhands/users/github:<BOB_ID>/settings.json      # "gemini-2.5-pro"
```

### Step 3 — persistence across app restarts (AC: persist)

- [ ] **Fully kill** the PocketHands app on alice's device (swipe from recents /
      force-stop — not just background it), then relaunch and sign back in if
      prompted.
- [ ] Settings → LLM Profiles → the tile still reads **`Currently: gpt-5`**.
      (Proves the value is server-persisted, not in-memory/local — it survived a
      cold start.)
- [ ] Repeat the kill-and-relaunch on bob's device → tile still
      `Currently: gemini-2.5-pro`.

### Step 4 — each user starts a Ralph loop; they don't interfere (AC: non-interference, I1/I3/I4)

- [ ] On alice's device: open **Active Loops** (or wherever loops start) → start
      a Ralph loop on the small test PRD.
- [ ] On bob's device: start a Ralph loop on a (separate copy of the) test PRD.
- [ ] **I1 — disjoint conversation lists:** in alice's chat list a conversation
      titled like **`Ralph loop: …`** appears; in bob's chat list a *different*
      `Ralph loop: …` conversation appears. **Alice does NOT see bob's loop
      conversation, and vice-versa.**
- [ ] **I3 — per-user sandbox (Joseph, host):** the two loops hit two different
      sandbox containers:

```bash
docker ps --format '{{.ID}}  {{.Names}}  {{.Status}}' | grep -i sandbox
# expect two distinct containers, one per user; not a shared one.
```

- [ ] **I4 — no cross-user artifact reachability:** using alice's JWT, attempts
      to read bob's conversation 404/403 (and vice-versa). Spot-check with curl:

```bash
# As alice, try to GET bob's conversation id → expect 403/404, NOT 200.
curl -sS -o /dev/null -w '%{http_code}\n' \
  -H "Authorization: Bearer <ALICE_JWT>" \
  "https://<your-pockethands-host>/api/v1/conversation/<BOB_CONV_ID>/events/search"
```

- [ ] **Non-interference:** both loops make progress independently (each emits
      its own `RALPH_*` markers); neither stalls, errors, or mutates the other's
      `.ralph/` or sandbox files. Let each run ≥1 iter to confirm.

---

## 4. Pass criteria

✅ **PASS** if all hold:
1. The **`Default Ralph Wiggums Loop Model`** tile renders with that exact label
   for both users.
2. alice and bob each persist a **different** profile; each user's value is
   independent (writing one never changes the other) — verified in-app AND in the
   two distinct `~/.openhands/users/github:<id>/settings.json` files.
3. Each value **survives a cold app restart** (server-persisted).
4. Two simultaneous loops produce **disjoint** chat-list conversations (I1), hit
   **distinct sandbox containers** (I3), and neither user's JWT can read the
   other's conversation (I4) — and the loops run without interfering.

❌ **FAIL / triage:**
- Tile label differs in case/wording → Flutter regression in
  `llm_profiles_screen.dart` (`DefaultRalphRunnerProfileTile.label`).
- bob's pick changes alice's subtitle, or both settings.json show the same value
  → cross-user write leak; check JWT-scoped settings write path (server §7.3).
- Value resets to "Not set" after restart → the write isn't persisting
  server-side; verify the `{agent_settings_diff:{default_ralph_runner_profile:…}}`
  PUT reached the server and merged (not a local-only setState).
- alice sees bob's `Ralph loop: …` conversation → isolation break; the inherited
  `GitHubOAuthUserAuth` namespace / per-conversation `sandbox_id` is not scoping
  reads (PRD §3.1 G3 / §11.4 I1). Stop and file a security issue — do NOT ship.
- One container for both loops → sandbox isolation regressed (I3).

---

## 5. Cleanup

```bash
# Per user, in-app: archive/delete the test "Ralph loop: …" conversation.
# Server (Joseph), optional — remove throwaway test users' state:
#   rm -rf ~/.openhands/users/github:<ALICE_ID> ~/.openhands/users/github:<BOB_ID>
# Revoke the throwaway provider keys at the provider console.
```

---

## 6. Sign-off

| Field | alice | bob |
|-------|-------|-----|
| GitHub `github:<id>` | _________ | _________ |
| Profile picked | _________ | _________ |
| Tile label exact (`Default Ralph Wiggums Loop Model`)? | ☐ yes ☐ no | ☐ yes ☐ no |
| Subtitle `Currently: <profile>`? | ☐ yes ☐ no | ☐ yes ☐ no |
| Independent of the other's write (I2)? | ☐ yes ☐ no | ☐ yes ☐ no |
| Survived cold restart? | ☐ yes ☐ no | ☐ yes ☐ no |
| Loop conversation visible only to self (I1)? | ☐ yes ☐ no | ☐ yes ☐ no |
| Distinct sandbox container (I3)? | ☐ yes ☐ no | ☐ yes ☐ no |
| Other's JWT cannot read my conversation (I4)? | ☐ yes ☐ no | ☐ yes ☐ no |

| Field | Value |
|-------|-------|
| Run by | Joseph |
| Date run | _____________ |
| Server URL | _____________ |
| Result | ☐ PASS ☐ FAIL (notes: __________) |

When Joseph completes this and it PASSes, the tracker box and PRD §12 line for
this acceptance criterion are satisfied by the real run; this doc is the record.
