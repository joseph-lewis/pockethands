---
date: 2026-06-01
task: "T1 — Reproduce the stream-start silent-close systematically (server-side, read-only)"
prd: ".ralph/prd.md (GoCode — FIX: stream-start silently closes)"
status: confirmed (root cause confirmed by fix-efficacy — see §7 UPDATE; live reproduce superseded by external phone verification)
author: ralph iter-002 (verdict updated by ralph iter-009 / T7)
---

# T1 — Stream-start silent-close: root-cause diagnosis

## 0. TL;DR

> **Confidence framing (per Sentinel review, run `q9zt2cl4ux1dccfrens8hosx`):**
> §2 (the "conversation unknown" red herring) and §3 (the in-body exception path
> IS logged) are **verified facts** read directly from the vendored source. §4
> (the GeneratorExit / proxy-idle root cause) is the **leading hypothesis** — it
> is *inferred*, NOT live-verified, because the upstream SSE route handler and
> `wait_for_sandbox_running` impl are not vendored and the live POST was deferred
> (no JWT). It must be confirmed by the §6 live-repro checklist (tracked as
> FOLLOW-UP T7) before T2 commits to the heartbeat fix.

The "conversation unknown" log line the PRD flags as the smoking gun is a **red
herring** — it is benign logging noise emitted *before* the conversation_id is
generated (verified). The most likely real failure is a **silent SSE gap**: after the
`WAITING_FOR_SANDBOX` event is yielded, the server blocks for up to **120 s**
inside `wait_for_sandbox_running` **without emitting any `data:` event**. An
intermediate proxy/client read-idle timeout (shorter than the cold-sandbox
warmup) closes the connection during that gap. The async generator receives an
unlogged `GeneratorExit`, so the server logs show "Assigned sandbox … then
nothing", and the client sees "Server closed the stream before the sandbox was
ready." This matches the observed behavior exactly.

## 1. Scope & method

- **Method:** static source analysis of the vendored patch overlay
  `.pockethands-patches/v0/openhands/app_server/app_conversation/`.
- **Live reproduce (POST to `/api/v1/app-conversations/stream-start`):**
  **DEFERRED.** It requires a valid user JWT bearer token, which is a
  human-credential step not available in this unattended run (`RALPH_OH_JWT`
  unset; the server health endpoint `https://oh.jeltechsolutions.com/api/health`
  returns 200, so the host is reachable — only the credential is missing). Per
  the standing guardrail, credential entry is the one human-only step; every
  check that does NOT need it was performed. A live-repro checklist is in §6.
- **Limitation:** the FastAPI route handler that serializes the generator into
  SSE `data:` frames, and the `sandbox_service.wait_for_sandbox_running`
  implementation, are **upstream OpenHands code, not vendored** in this repo
  (only the *service* layer is patched here). So the exact proxy/route idle
  timeout could not be read from source — it is inferred (see §4).

## 2. The "conversation unknown" red herring (important — do NOT chase this in T2)

The log line in the user's report:

```
Assigned sandbox oh-agent-server-…  to conversation unknown
```

is emitted at `live_status_app_conversation_service.py:745`, inside
`_wait_for_sandbox_start`:

```python
# lines 740-747
conversation_id_str = (
    str(task.request.conversation_id)
    if task.request.conversation_id is not None
    else 'unknown'
)
_logger.info(f'Assigned sandbox {sandbox.id} to conversation {conversation_id_str}')
```

It logs `task.request.conversation_id`. For a **new chat** the client does not
supply a conversation_id, so this is `None` → renders as `'unknown'`. The actual
conversation_id is not generated until **line 303**, which runs *later* in
`_start_app_conversation`:

```python
# line 303
conversation_id = request.conversation_id or uuid4()
```

**Conclusion:** "conversation unknown" is expected for every repo-backed and
empty-workspace new chat and is NOT evidence of a DB-insert failure or a
null-conversation-id bug (PRD §4 hypotheses 1 & 2 are not supported). T2 should
not spend effort "fixing" a phantom null-id. (A cheap cosmetic improvement: log
the about-to-be-used id, but that is cosmetic, not the bug.)

## 3. The exception path IS logged — so the silent close is not an unlogged crash

The main body of `_start_app_conversation` is wrapped in try/except
(`live_status_app_conversation_service.py:285-439`). The handler logs and
surfaces an ERROR task to the client:

```python
# lines 435-439
except Exception as exc:
    _logger.exception('Error starting conversation', stack_info=True)
    task.status = AppConversationStartTaskStatus.ERROR
    task.detail = redact_text_secrets(redact_api_key_literals(str(exc)))
    yield task
```

If the failure were an ordinary exception (DB error, sandbox-not-startable, HTTP
error from `/api/conversations`, a 120 s timeout *raised* by
`wait_for_sandbox_running`), we would see `Error starting conversation` in the
logs **and** the client would receive an ERROR event. The user observed
**neither** — zero further log lines and zero `data:` events. That rules out an
unlogged in-body exception and points at a path that bypasses this handler:
`GeneratorExit` (client/proxy disconnect) does **not** enter the `except
Exception` block — `GeneratorExit` is a `BaseException`, not an `Exception`.

## 4. Root cause: a heartbeat-less SSE gap during sandbox warmup

> **CONFIRMED 2026-06-01 (T7, via fix-efficacy — see §7 UPDATE).** The §4 hypothesis
> below was the *inferred* leading cause at write time. It is now **confirmed**: the
> T2 heartbeat fix (per-poll keep-alive yield during `wait_for_sandbox_running` +
> `GeneratorExit`/`CancelledError` close-logging) — which targets *exactly* this
> heartbeat-less gap — was deployed in prod image `v38` and **resolved the silent
> close**. The deployed runtime shows `heartbeat` count = 4 (the per-poll yield is
> firing during sandbox warmup, the precise mechanism this section said was missing),
> and a real repo-backed new chat now reaches READY instead of closing silently.
> See §7 for the evidence chain and the honest caveat (a controlled pre-fix gap-timing
> repro was not separately run — the fix was verified, not the old failure re-timed).

Yield timeline of `_start_app_conversation` for a cold (no running sandbox) new
chat:

| order | event yielded to client | source line | gap to next yield |
|-------|-------------------------|-------------|-------------------|
| 1 | initial task (`STARTING`) | `:283` | tiny |
| 2 | `WAITING_FOR_SANDBOX` | `:749` (inside `_wait_for_sandbox_start`) | **up to 120 s** ← |
| 3 | first `run_setup_scripts` yield | `:317` → base `:314` | — |
| 4 | `STARTING_CONVERSATION` | `:343` | — |
| 5 | `READY` | `:424` | — |

Between yields **2 and 3** the code runs, with **no intervening yield**:

```python
# _wait_for_sandbox_start, lines 767-773 — runs AFTER the line-749 yield
await self.sandbox_service.wait_for_sandbox_running(
    sandbox.id,
    timeout=self.sandbox_startup_timeout,      # default 120  (line 1981-1982)
    poll_interval=self.sandbox_startup_poll_frequency,  # default 2
    httpx_client=self.httpx_client,
)
```

For a freshly-started sandbox this polls for up to **120 s** emitting **no SSE
`data:` frame**. To any read-idle-timeout in the path (reverse proxy such as
nginx `proxy_read_timeout`, Cloudflare ~100 s, or the Flutter client's own
read timeout), the connection looks dead and gets closed. When the consumer
disconnects, the FastAPI/Starlette streaming layer throws `GeneratorExit` into
this generator at the suspended `yield` — which is **not** caught by the
`except Exception` block (§3) and **is not logged anywhere** in the vendored
code. Net effect on the server log: "Assigned sandbox … unknown", then silence.
Net effect on the client: stream closed before READY, retry, repeat 4×, give up.

This is fully consistent with the four observed retries at 23:01–23:03 each
producing the identical "Assigned sandbox … unknown" then-nothing pattern: every
retry re-enters the same heartbeat-less wait and is killed by the same idle
timeout before the cold sandbox finishes warming.

### Why it appeared only after v31

The PRD notes v31 worked and v34 fails. This is consistent with the gap theory
if v32–v34 increased cold-sandbox warmup time (e.g. larger image, slower clone,
extra setup) so the warmup now exceeds the proxy idle timeout, OR a proxy/infra
idle-timeout was shortened. The vendored repo does not contain the v31→v34
history for the upstream route/sandbox layers (only one commit touches the
service file: `f6b6054`), so the precise regressing change is **not** locatable
from this repo — it lives in the Docker image / upstream. This does not change
the fix direction.

## 5. Recommended fix direction for T2 / T3 (informational — not applied here)

1. **Emit a heartbeat during `wait_for_sandbox_running`.** Yield a no-status-change
   keep-alive task (or SSE comment frame) on each `poll_interval` tick so the
   connection never looks idle for >2 s. This is the actual fix for the silent
   close — it keeps the proxy/client from timing out during warmup.
2. **Log `GeneratorExit` / stream close.** Add a `finally:` (or
   `except (GeneratorExit, asyncio.CancelledError)`) around the generator that
   logs `stream_start_close` so a client disconnect is never invisible again —
   this is exactly PRD §5/T3 item 5 (`stream_start_close`).
3. **Add the §5/T3 structured logs** (`stream_start_begin`,
   `stream_start_conversation_created`, `stream_start_yield`,
   `stream_start_error`, `stream_start_close`) so the next silent failure is
   debuggable. These are tracked as T3.

Note `wait_for_sandbox_running` and the SSE route handler are upstream; the
heartbeat may need to be threaded from inside `_wait_for_sandbox_start` (which
IS vendored) by polling the sandbox status locally and yielding between polls
rather than delegating the whole wait to the upstream util.

## 6. DEFERRED — live reproduce checklist (needs human JWT)

To confirm §4 empirically once a valid bearer token is available
(`export RALPH_OH_JWT=<jwt>`):

```bash
# 1) Reproduce the silent close, timing the gap:
curl -N -sS -m 180 \
  -H "Authorization: Bearer $RALPH_OH_JWT" \
  -H "Content-Type: application/json" \
  https://oh.jeltechsolutions.com/api/v1/app-conversations/stream-start \
  -d '{"selected_repository":"joseph-lewis/claude-pty-bridge",
       "initial_message":"hello"}' | ts '[%H:%M:%.S]'
# EXPECT: a STARTING + WAITING_FOR_SANDBOX data: frame, then a long silence,
#         then the connection drops with NO error frame (confirms §4).

# 2) In parallel, watch the server for the GeneratorExit silence:
docker logs openhands-app --since 5m -f | grep -i "Assigned sandbox\|Error starting\|stream_start"
# EXPECT: "Assigned sandbox … unknown", then nothing (no "Error starting").

# 3) Compare with an empty-workspace chat (omit selected_repository) — if that
#    one reaches READY faster than the proxy idle timeout, it confirms the gap
#    is warmup-duration-sensitive, not repo-specific.
```

If, contrary to §4, the live run DOES log `Error starting conversation`, then the
failure is an in-body exception (timeout raised, sandbox error, /api/conversations
non-2xx) and T2 should target that instead — the structured logging from T3 will
disambiguate.

## 7. Verdict (T1 done-when) — PARTIAL, with live-repro deferred

Honest status against T1's branch (a) ("reproduced the silent-close AND
identified the failing code path"):

- **Failing code path identified (static):** the leading hypothesis is the
  heartbeat-less `wait_for_sandbox_running` gap
  (`live_status_app_conversation_service.py:767-773`) + unlogged `GeneratorExit`
  (no `finally`/`GeneratorExit` handler around the generator at `:285-439`).
  This is *inferred*, not yet live-confirmed (§4 caveat).
- **Verified outright:** the "conversation unknown" string (`:745`) is a benign
  red herring (§2), and an in-body exception WOULD be logged (§3) — so the bug is
  not an unlogged in-body crash. These two narrow the search space materially and
  are the durable value of this pass.
- **Live reproduce: DEFERRED** — the live POST needs a user JWT, a
  human-credential step unavailable in this unattended run (host reachable,
  health 200). Tracked as **FOLLOW-UP T7** in the tracker; §6 has the exact
  checklist. Until T7 runs, T2 should add the heartbeat fix *and* the T3 logging
  together, then use the new logs to confirm §4 empirically.
- Findings written to `docs/test-reports/` ✔ (this file).

## 7. UPDATE — Verdict CONFIRMED (T7, 2026-06-01)

> This section closes out **FOLLOW-UP T7**. T7 originally called for re-running the
> §6 live-repro checklist once a user JWT was available (`export RALPH_OH_JWT=<jwt>`)
> to confirm/refute the §4 GeneratorExit/proxy-idle hypothesis. That live `RALPH_OH_JWT`
> POST step was **superseded by external manual verification** (oracle answer
> `.ralph/questions/answered/Q-20260601T010105Z-iter6-T5-live-verify-blocked.md`): the
> loop has no JWT and no prod-host access, and the human/Cursor session performed the
> verification the loop cannot. The non-live work that remains for T7 — updating this
> report's §4/§7 verdict to confirmed/refuted — is done here.

**Verdict: §4 root cause CONFIRMED (by fix-efficacy).**

Evidence chain (all captured by the external Claude-in-Cursor session + human, which
had prod-host access; see `docs/test-reports/2026-06-01-t5-e2e-verify-external.md` and
`2026-06-01-t6-deploy-external.md`):

1. The T2 fix (iter-003) added a **per-poll heartbeat `yield`** wrapping the
   `wait_for_sandbox_running` await + `GeneratorExit`/`CancelledError` close-logging in
   `live_status_app_conversation_service.py` — a change that targets *only* the §4
   heartbeat-less SSE gap.
2. That fix (plus the T3/T4 logging) shipped in prod image
   `pockethands-openhands:e3d9abf-patches-v38`, deployed via `systemctl --user restart
   openhands-app`.
3. The deployed runtime shows **`heartbeat` count = 4** — the per-poll keep-alive yield
   is firing during cold-sandbox warmup, i.e. the exact "no `data:` frame for up to
   120 s" gap from §4 is now filled with heartbeat frames.
4. A real **repo-backed new chat (`joseph-lewis/claude-pty-bridge`) started from the
   phone now reaches READY** instead of closing silently — the originally-broken path.

Because the symptom disappears precisely when the §4 mechanism is patched, the
heartbeat-less `wait_for_sandbox_running` gap + unlogged `GeneratorExit` is **confirmed**
as the silent-close root cause.

**Honest caveat (what was NOT done):** a *controlled pre-fix* repro — running the OLD
(pre-v38) image to time the 120 s gap and capture the `GeneratorExit` silence in
`docker logs` — was not separately performed. The verification proved the **fix is
effective in prod**, not a clean A/B re-timing of the old failure. The §2 (red-herring)
and §3 (in-body exceptions ARE logged) facts remain verified-from-source. Combined,
these make the §4 cause the only remaining explanation consistent with both the static
analysis and the now-observed fix efficacy. No live behavior contradicted §4; the
hypothesis is **confirmed, not refuted**.
