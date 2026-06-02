# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T0_HOST_REACHABLE: Confirm the WSL host is reachable (SSH to MVRAdmin@100.74.102.102 succeeds) and has >5GiB free memory (`free -h`). If unreachable, HALT and surface to human — do not loop. Run the §7.1 cleanup of paused agent-server containers and record before/after `docker ps --filter name=agent-server | wc -l` and `free -h`.
- [x] T1_ISOLATE_MODEL_VS_SDK: Run the §4 repro with a TOOL-REQUIRING prompt against BOTH the `sonnet` profile (openai/cp/claude-sonnet-4-7) AND the `opus` profile. Record the exact model string each resolves to (GET /api/v1/settings). Determine: does Opus complete a tool-using turn while Sonnet wedges? Document the verdict (model-specific vs SDK-wide) — this routes the rest of the fix.
- [x] T2_CAPTURE_LLM_RESPONSE: Enable DEBUG logging in the sandbox (LITELLM_LOG=DEBUG / agent SDK debug) and capture the RAW /chat/completions response the agent fails to act on. Confirm whether `tool_calls` is present + OpenAI-schema-compliant and what `finish_reason` is. Attach the redacted payload to the report.
- [x] T3_FIX_PROXY_OR_MODEL: IF T1/T2 show it's model/proxy-specific — fix the LiteLLM proxy so cp/claude-sonnet-4-7 returns OpenAI-style tool_calls AND add it to model_prices_and_context_window.json (or proxy model_info) so capabilities metadata is correct (some SDKs gate tool-calling on this). Apply via overlay patch in .pockethands-patches/v0/ + image rebuild (deploy runbook §2.5). NEVER edit backend Python on the Mac.
- [x] T4_FIX_SDK_STALL: IF T1 shows ALL models wedge — trace the agent step loop (openhands/sdk/agent/base.py) to find where execution stops after the LLM returns; fix the swallowed exception / unresolved await. Apply via overlay patch + rebuild.
- [ ] GATE1_TOOL_TURN_COMPLETES: Via send-message, prompt "Read AGENTS.md in the repo root and reply with the number of top-level ## headings." Within 120s the events stream MUST show an agent ActionEvent (file read) AND a final agent MessageEvent with a numeric answer AND execution_status transitions to finished/idle (NOT stuck running). Attach before/after events dump.
- [ ] GATE2_SEND_MESSAGE_200: A single send-message with a tool-requiring prompt returns HTTP 200 within the app-server timeout (OR the fix switches to async 202/200-immediate + agent runs in background — either acceptable if GATE1 passes). Document which behavior was chosen.
- [ ] GATE3_FLUTTER_APP_E2E: Script the API-equivalent of a real GoCode app chat (user's normal model, message requiring a file read/edit) receiving a real response. Leave explicit human-verification instructions in the report for confirming in-app.
- [ ] GATE4_RALPH_LOOP_3_CLEAN_ITERS: Restart the openhands-conversation runner against the live server; it must complete >=3 consecutive iterations each producing real agent output (file reads/edits/commits in events) with NO RALPH_API_OFFLINE / persistent-502. Attach runner.log + one iter's agent.log.
- [ ] GATE5_NO_SANDBOX_LEAK: After the 3 clean iters, host has <= (baseline+1) oh-agent-server-* containers (runner reuses ONE conversation/sandbox or cleans up). Verify with docker ps count.
- [ ] SIDE_IDLE_SANDBOX_REAPER: Add a server-side idle-sandbox reaper (background task that `docker rm`s oh-agent-server-* containers idle > ~30min, configurable). Apply via overlay patch + rebuild. This is the multi-user scaling blocker that caused the 40-container accumulation.
- [ ] REPORT: Write the completion report to docs/test-reports/ with: model strings resolved, raw LLM payload (redacted), GATE1 events dumps, GATE4 runner.log excerpt, GATE5 container count, and the final root-cause + fix narrative.
- [ ] FOLLOW-UP_T2_INSANDBOX_DEBUG: (optional, raised iter-003) Literal in-sandbox capture — enable LITELLM_LOG=DEBUG on a live sonnet sandbox, send the GATE1 tool-prompt, and dump the byte-exact /chat/completions request+response from the sandbox container logs. iter-003 satisfied T2's substance via a proxy-boundary capture (see 2026-06-02-T2-capture-llm-response.md) which deterministically established tool_calls/finish_reason; this item only adds byte-for-byte proof of the sandbox SDK's exact request shaping. Skip if T3 changes the model and re-runs GATE1 anyway.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
