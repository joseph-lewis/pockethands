---
tags: [test-report, pockethands, ralph, capability-probe, deploy, live-verify]
date: 2026-06-04
prd: "PRD — Ralph/Autopilot Agentic-Capability Gate + Context-Overflow Clarity"
task: "T7 — Deploy overlay → new image tag → WSL → LIVE probe verification (Sonnet vs Opus) → completion report"
image: "pockethands-openhands:e3d9abf-patches-v43"
status: deployed-and-live-verified (with one documented deferral)
---

# T7 — Capability-Probe Deploy (v43) + Live Verification

## Summary

The T1+T2 **server overlay** for the Agentic-Capability Gate PRD was deployed to
the live WSL host as a new image tag **`pockethands-openhands:e3d9abf-patches-v43`**
(built `FROM` the running `:v42` reaper image), the `openhands-app` systemd unit
was repointed to v43 and restarted, and the new probe endpoint was exercised
**LIVE** against `https://oh.jeltechsolutions.com` with the user's JWT.

- **Capability-probe endpoint is LIVE and correctly classifies real tool-callers**
  (`agentic_capable:true, reason:ok`) and inconclusive/unreachable cases
  (`reason:provider_error`, soft — never blocks per §3.5).
- **API key never appears in any probe response body** (10+ probes checked) **or
  in the container logs** (`key_like_log_lines=0`).
- Live server healthy on v43 (`public=200`).

One sub-step is **deferred** (documented below): the canonical Sonnet→FAIL
(`model_returned_no_tool_call`) live case could not be exercised because no
Sonnet-class profile exists in the test account and one cannot be created
unattended without the cp/-proxy api_key (key-safe boundary). That negative
classification is covered by T1's 20 mocked unit tests.

## Deploy steps performed (Mac-first → WSL, per PRD §5.2)

1. **Authored on the Mac, in git** (already committed in T1/T2):
   `routes/llm_capability.py` (new), `app_server/app.py` (router mount),
   `push/ralph_events.py`, `routes/ralph.py`, `services/ralph_supervisor.py`
   (`last_block_reason` read/forward).
2. **New Dockerfile** `openhands-build/Dockerfile.v43` (Mac, committed) —
   `FROM pockethands-openhands:e3d9abf-patches-v42`, copies the 5 overlay files
   into both `/app` (runtime) and `/app/.pockethands-patches/v0` (forensics
   mirror), mirroring the v42 doubled-COPY convention.
3. **Synced** the overlay files + Dockerfile.v43 to the WSL build context
   `/home/claude/openhands-build/current/` (md5-verified each transfer).
4. **Built** `:v43` (overlay build, ~3 s) and **smoke-tested the image** before
   touching the live service:
   - `from openhands.app_server.app import app` → `APP_IMPORT_OK`
   - mounted route: `/api/v1/llm-profiles/{profile_name}/capability-probe`
   - `send_ralph_event` + `NotifyRequest` carry `last_block_reason` → both `True`
5. **Repointed** `/home/claude/openhands-app.env` `POCKETHANDS_IMAGE` → `:v43`
   (backup saved `openhands-app.env.bak-pre-v43-*`) and `systemctl --user restart
   openhands-app`. Verified `active` + container `Up` on `:v43` + `public=200`.

## ⚠️ Critical incident during deploy (caught + recovered)

A first naive deploy attempt **wholesale-copied the current Mac `app.py`** over
the v42 image. The Mac overlay `app.py` has diverged **ahead of the deployed
image across several unrelated PRDs** — it imports `git_ops_router`,
`conflict_router`, `project_settings_router` (and `ralph.py` imports
`classify_task_route` / queue-reorder; `ralph_supervisor.py` adds
`oracle_prime_model_override`). The v42 image does **not** contain
`server/routes/git_ops.py`, so the app crashed on boot:

```
File "/app/openhands/app_server/app.py", line 411, in <module>
    from openhands.server.routes.git_ops import git_ops_router
ModuleNotFoundError: No module named 'openhands.server.routes.git_ops'
```

The live server went 502 for ~2 min. **Recovery:** rolled the env file back to
`:v42` and restarted → `public=200` restored. Then re-did the deploy
**surgically**: built v43's `app.py` / `ralph.py` / `ralph_supervisor.py` from
the **v42 image's known-good files + ONLY this PRD's in-scope hunks** (verified
each patched file diffs from its v42 base by exactly the `llm_capability` mount /
`last_block_reason` additions and nothing else). `ralph_events.py` is 100%
in-scope `last_block_reason` so the full Mac version was used as-is.
`llm_capability.py` is a self-contained new module whose deps
(`ralph_runner_profile`, `user_auth`) are present in the v42 image (`IMPORTS_OK`).

(A second, harmless slip: the first env edit left an inline `(comment)` after the
`POCKETHANDS_IMAGE=` value, which broke the `set -a; source env` in `run.sh`.
Fixed by making the active image line a bare `KEY=value`.)

## Live probe results (PRD §6 GATE 1 / GATE 6)

`POST /api/v1/llm-profiles/<name>/capability-probe`, `Authorization: Bearer <JWT>`
(JWT/key redacted). Probe read-timeout is `timeout_s=8.0` (hardcoded in T1).

| Profile (saved name) | Model (as stored) | agentic_capable | reason | latency | key in body? |
|---|---|---|---|---|---|
| `haiku` | `openai/cp/claude-haiku-4-5` | **true** | **ok** | 2954 ms | no |
| `haiku` (retry) | `openai/cp/claude-haiku-4-5` | **true** | **ok** | 5376 ms | no |
| `opus` | `openai/cp/claude-opus-4-7` | **true** | **ok** | 7421 ms | no |
| `opus` (retry) | `openai/cp/claude-opus-4-7` | false | provider_error (ReadTimeout) | 8028 ms | no |
| `claude-opus-4-7-xhigh` | `cp/claude-opus-4-7-xhigh` | false | provider_error (ReadTimeout) | 8026 ms | no |
| `claude-opus-4-8-xhigh` | `cp/claude-opus-4-8-xhigh` | false | provider_error (ReadTimeout) | 8019 ms | no |
| `sonnet` (⚠ mislabeled) | `openai/cp/claude-opus-4-8` | false | provider_error (ReadTimeout) | 8021 ms | no |
| `qwen2.5-coder-7b-8bit` | local MLX | false | provider_error (HTTP 400) | 62 ms | no |
| `gemma-4-26b-a4b-it-4bit` | local MLX | false | provider_error (HTTP 400) | 21 ms | no |

**GATE 1 / GATE 6 — PASS half: CONFIRMED LIVE.** `haiku` and `opus` real
tool-calling models return `agentic_capable:true, reason:ok`. No `api_key` in any
response (server-log scan: `key_like_log_lines=0`). 404 for an unknown profile
(route is mounted, not an SPA fallthrough).

**Soft-fail behaviour: CONFIRMED LIVE.** Timeouts and HTTP-400s classify as
`provider_error` (inconclusive) → the gate does NOT block (PRD §3.5). Correct.

## Findings / deferrals

1. **DEFERRED — clean Sonnet→FAIL (`model_returned_no_tool_call`) not shown live.**
   No Sonnet-class profile exists in the test account (the `sonnet`-named profile
   actually maps to `openai/cp/claude-opus-4-8`, which tool-calls → PASS). Creating
   a real `cp/claude-sonnet-*` profile unattended requires the cp/-proxy api_key,
   which the probe/settings surface keeps key-safe (cannot be read). The negative
   classification is covered by T1's 20 mocked unit tests (`tests/llm_capability/
   test_capability_probe.py`). **Manual one-liner for a human** (in the app or via
   the LLM-profile PUT): add a profile with model `openai/cp/claude-sonnet-4-7`
   and the existing cp/ proxy base_url+key, then
   `POST /api/v1/llm-profiles/<that-name>/capability-probe` → expect
   `agentic_capable:false, reason:model_returned_no_tool_call`.

2. **FINDING — probe `timeout_s=8.0` is too tight for reasoning-Opus via the cp/
   proxy.** `opus` lands a tool call in ~7.4 s (PASS) but is right at the 8 s
   ceiling — a retry timed out (`provider_error`); the `*-xhigh` reasoning
   variants always exceed 8 s. A genuinely capable model is thus intermittently
   mislabelled `provider_error` (soft, so it never *blocks*, but the UI tile won't
   show a green "ok"). Recommend raising the read timeout (e.g. 20–30 s) for the
   server-side probe, or making it configurable. **T1-scope**, out of T7 — see the
   follow-up tracker line.

3. **NOTE — profile naming is misleading.** `sonnet` → `cp/claude-opus-4-8`. Not a
   bug in this PRD; flagged so future live tests don't trust the name.

4. **NOTE — `/api/v1/ralph/status` is not on `app_server/app.py`.** The
   `ralph_router` (`prefix=/api/v1/ralph`) is mounted on a different app surface,
   so a GET to `app_server`'s `/api/v1/ralph/status` returns the SPA. The T2
   read-side change (`last_block_reason` in `RalphSupervisor.get_status()` payload
   + `NotifyRequest` + `send_ralph_event`) is **deployed and verified present via
   in-image introspection** (smoke test), independent of which app mounts the
   ralph router. GATE 5's runtime surfacing rides the existing status path.

## Gate status

- **GATE 1** (probe classifies tool-caller; key-safe): **PASS live** for the
  tool-caller half; FAIL-half by unit tests + deferred live (see #1).
- **GATE 6** (deployed + live-verified, not unit-tests-alone): **PASS** — new
  image tag built, deployed to WSL, probe exercised live with the user's JWT,
  key-safe in body + logs.
- GATE 2/3/4/5 are client/runtime/driver gates verified in T1–T6 (unit tests);
  T2's server read-side for GATE 5 is deployed in v43.

## Rollback

`cp /home/claude/openhands-app.env.bak-pre-v43-<ts> /home/claude/openhands-app.env`
then `sed -i 's/^POCKETHANDS_IMAGE=.*/POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v42/'`
and `systemctl --user restart openhands-app`. (The `:v42` image is retained.)
