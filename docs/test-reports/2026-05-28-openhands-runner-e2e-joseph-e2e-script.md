# Joseph E2E runbook — `openhands-conversation` runner against a real PocketHands server

> **Status: DEFERRED — Joseph runs E2E.** Ralph cannot perform this step
> unattended (it needs a live PocketHands server + a real per-user JWT + a real
> Ralph loop iter driven against a real LLM). Per Joseph's standing E2E policy
> (PRD §10.6, §11.1 step 6) Ralph's deliverable is THIS runbook; the live run is
> Joseph's job.
>
> Covers tracker acceptance box:
> *"`ralph_run.sh --runner-kind openhands-conversation --prompt-file <tmp.md>`
> against a real PocketHands server with a real user JWT actually runs an iter
> and emits a `RALPH_*` marker."*
>
> The companion multi-user app-level smoke (test users `alice`/`bob`, persistence
> across restarts, non-interfering loops) is PRD §10.6 steps 1–6 + §11.4 and has
> its own tracker box / runbook — out of scope for this doc.

- **Date written:** 2026-05-28
- **PRD:** `.ralph/prd.md` (POCKETHANDS_RALPH_MULTI_MODEL_RUNNER) §10.6, §11.4, §12
- **Author:** Ralph (iter-010) — code shipped iters 002–009
- **Runs on:** Joseph's Mac (the host where Ralph loops normally run)

---

## 0. What this proves

A `runner.kind == "openhands-conversation"` Ralph iter, given a live PocketHands
server URL and a real user JWT, drives one iteration as a user-turn into the
user's server-managed OpenHands conversation and prints exactly one `RALPH_*`
marker as the last non-empty line of its output — **with no `claude` binary, no
`tmux`, and no Anthropic credentials present** (that no-deps claim is box 10,
already verified by `tests/scripts/test_oh_path_no_claude_deps.sh`; this runbook
re-confirms it against a REAL server instead of the fake one).

The fast, hermetic version of this already passes in CI-style tests Ralph runs:
- `tests/scripts/test_ralph_runner_openhands.sh` (T-B1..T-B8, stubbed curl)
- `tests/scripts/test_ralph_oh_runner_integration.sh` (real curl/sockets against
  a stdlib `fake_oh_server.py`)
- `tests/scripts/test_oh_path_no_claude_deps.sh` (claude/tmux shims never fire)

This runbook is the **real-server** upgrade those tests deliberately cannot do.

---

## 1. Prerequisites (Joseph provides — Ralph cannot)

| Need | Why Ralph can't | How Joseph gets it |
|------|-----------------|--------------------|
| Live PocketHands/OpenHands server URL | No server reachable in the loop sandbox | The deployed instance, e.g. `https://<your-pockethands-host>` |
| A real per-user JWT | A credential Ralph must never synthesize/commit | Sign into the PocketHands app as a test user, copy the bearer token (DevTools → Network → any `/api/...` request → `Authorization: Bearer …`), or mint one server-side |
| `curl`, `jq` on PATH | (Ralph has these — listed for completeness) | `brew install jq` if missing |
| At least one configured `LlmProfile` for that user | Server-side per-user state | Set one in the app's LLM Profiles screen |

> **JWT hygiene:** never paste the JWT into a file that gets committed. Export it
> into the shell only (`export RALPH_OH_JWT=…`) and `unset` it when done. The
> runner logs the JWT NOWHERE (PRD §8.6 — it travels only as the
> `Authorization` header, never in URLs or logs).

---

## 2. Config the loop needs

The runner reads everything model/server-specific from
`<workspace>/.ralph/config.json` → `runner.openhands`. Point it at a SCRATCH
project (don't run this against the live `OpenHandApp` `.ralph/` — it would touch
this repo's tracker). Create a throwaway dir:

```bash
SCRATCH="$HOME/ralph-oh-smoke"
mkdir -p "$SCRATCH/.ralph"
cd "$SCRATCH"
git init -q && git checkout -q -b ralph/oh-smoke   # runner/driver expect a ralph/* branch
```

Write `$SCRATCH/.ralph/config.json` (fill in the two `<…>` values):

```json
{
  "project_name": "ralph-oh-smoke",
  "branch": "ralph/oh-smoke",
  "commands": { "test": ":", "lint": ":", "build": ":" },
  "runner": {
    "kind": "openhands-conversation",
    "openhands": {
      "base_url": "https://<your-pockethands-host>",
      "jwt_env": "RALPH_OH_JWT",
      "profile_name": "",
      "selected_repository": "",
      "selected_branch": "",
      "poll_interval_sec": 2,
      "system_message_suffix": ""
    }
  }
}
```

Notes:
- `jwt_env` names the env var the runner reads for the bearer token. Default is
  `RALPH_OH_JWT`; keep it.
- `profile_name` empty ⇒ the conversation uses the user's **active** LlmProfile
  (the one the new "Default Ralph Wiggums Loop Model" tile sets, or the global
  active profile). Set it explicitly to pin a specific model.
- `conversation_id` is intentionally absent ⇒ the runner CREATES a new
  conversation on the first iter and writes the id back into config + mirrors it
  to `.ralph/state.json`. A second run reuses it (sends a follow-up message).

Write a minimal per-iter prompt the agent can satisfy in one turn:

```bash
cat > "$SCRATCH/.ralph/iter-prompt.md" <<'EOF'
You are running inside a Ralph loop smoke test. Do nothing destructive.
Reply with a single short sentence confirming you received this turn, then
print exactly this line on its own final line and nothing after it:
RALPH_ITER_OK
EOF
```

---

## 3. Run it — two equivalent entry points

### 3a. Direct runner (matches the tracker's `--prompt-file` form most literally)

```bash
export RALPH_OH_JWT='<paste the real bearer token>'

# Optional: PROVE the no-deps claim by hiding claude/tmux + Anthropic creds.
# (Skip if you want a plain run; the runner never uses them anyway.)
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN 2>/dev/null

bash /Users/bigsms/.cursor/skills/ralph/scripts/ralph_runner_openhands.sh \
  --prompt-file "$SCRATCH/.ralph/iter-prompt.md" \
  --workspace  "$SCRATCH" \
  --idle-timeout-sec 120 \
  --total-timeout-sec 600 \
  --verbose ; echo "exit=$?"

unset RALPH_OH_JWT
```

> The git-tracked source mirror lives at
> `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` in this repo; the path
> above is the deployed global copy `ralph_run.sh` dispatches to. Use whichever
> is current on your machine — `diff` them first if unsure.

### 3b. Full loop driver (what the tracker line literally names)

The tracker writes `ralph_run.sh --runner-kind openhands-conversation
--prompt-file <tmp.md>`. **Heads-up — that's PRD shorthand, not the real flag
set:** `ralph_run.sh` selects the runner from `config.json` →
`runner.kind` (not a `--runner-kind` flag), and `--prompt-file` belongs to the
per-iter runner, not the driver. The driver builds each iter's prompt itself.
The faithful invocation is:

```bash
export RALPH_OH_JWT='<paste the real bearer token>'
bash /Users/bigsms/.cursor/skills/ralph/scripts/ralph_run.sh \
  --project-root "$SCRATCH" \
  --max-iter 1
unset RALPH_OH_JWT
```

With `runner.kind="openhands-conversation"` in `$SCRATCH/.ralph/config.json`, the
driver's preflight prints **"Runner is openhands-conversation — curl+jq present,
RALPH_OH_JWT set."** (no tmux/claude/Anthropic checks), then runs one iter via
`ralph_runner_openhands.sh`.

> The driver needs a tracker with at least one `- [ ]` box to pick. Add a dummy:
> `printf -- '- [ ] smoke\n' > "$SCRATCH/.ralph/tracker.md"` before running 3b.

---

## 4. Pass criteria

✅ **PASS** if all hold:
1. The runner's **last non-empty stdout line** is exactly a marker matching
   `^(RALPH_(ITER_OK|ITER_FAIL|QUESTION|ALL_DONE|WRONG_BRANCH|BLOCKED)|RALPH_ORACLE_(OK|DUPLICATE|FAIL))$`
   — for the prompt above, `RALPH_ITER_OK`.
2. Exit code `0` (the runner exits 0 on clean termination; the driver classifies
   the marker).
3. A new conversation appears in that user's PocketHands chat list titled like
   **"Ralph loop: …"**, and `$SCRATCH/.ralph/config.json` →
   `runner.openhands.conversation_id` was populated (also mirrored to
   `$SCRATCH/.ralph/state.json`).
4. (no-deps re-confirm) With `claude`/`tmux` absent and `ANTHROPIC_*` unset, the
   run still completes — proving the OH path needs none of them.

❌ **FAIL / triage:**
- `RALPH_BLOCKED: RALPH_OH_JWT not set` → you didn't `export RALPH_OH_JWT`.
- `RALPH_BLOCKED: runner.openhands.base_url not set` → fix config `base_url`.
- `RALPH_API_OFFLINE: …` repeating → server unreachable; check `base_url` and
  that `curl "$base_url/api/health"` returns 2xx.
- HTTP 401 on conversation create → JWT expired/invalid; mint a fresh one.
- Hangs with no output for >2 min → idle-timeout (120s above) should fire and
  emit a marker; if it truly wedges, `Ctrl-C` and capture the `--verbose` stderr
  log for a bug report.

---

## 5. Cleanup

```bash
unset RALPH_OH_JWT ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN 2>/dev/null
# Optionally archive the conversation in the app, and:
rm -rf "$HOME/ralph-oh-smoke"
```

---

## 6. Sign-off

| Field | Value |
|-------|-------|
| Run by | Joseph |
| Date run | _____________ |
| Server URL | _____________ |
| Test user | _____________ |
| Marker observed | `RALPH_____________` |
| Exit code | _____ |
| Conversation visible in chat list? | ☐ yes ☐ no |
| `conversation_id` persisted to config/state? | ☐ yes ☐ no |
| claude/tmux/Anthropic absent during run? | ☐ yes ☐ no |
| Result | ☐ PASS ☐ FAIL (notes: __________) |

When Joseph completes this and it PASSes, the tracker box and PRD §12 line for
this acceptance criterion are satisfied by the real run; this doc is the record.
