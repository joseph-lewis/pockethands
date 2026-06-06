# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T-DW1: Register `@bigsms/claude-workflows` as a bundled/opt-in stdio MCP (transport-first path, NOT a docker catalog YAML). Entry `{"command":"npx","args":["-y","@bigsms/claude-workflows","mcp"]}`; surface as opt-in toggle on the Global MCPs screen. Verify: with MCP enabled + creds set the agent can call `run_workflow` and gets `{runId,final,telemetry}`; with creds missing it returns the package's clean "run config" error (no crash).
- [x] T-DW2: Per-user creds wiring — provision each opt-in user's `~/.claude-workflows/credentials` (or `CLAUDE_WORKFLOWS_HOME` per-user path) so the MCP reaches the user's bridge with the user's key; key never enters repo/catalog/logs. Verify the MCP strips endpoint-ish tool args (no per-call endpoint override). Verify: two users with different keys each hit their own endpoint; A's key never visible to B; `status` prints `••••(redacted)`.
- [x] T-DW3: Ship the bundled microagent rule (attached on MCP opt-in, mirroring `sentinel.yml` bundled_rules) with §3.2 guidance: when to prefer `run_workflow`, the worker-isolation caveat, "small/sequential → normal turn." Verify (prompt eval, not hard assert): "audit every .dart file in lib/features for missing semantics labels" → agent chooses `run_workflow`; "rename this variable" → it does NOT.
- [x] T-DW4: Explicit Lane B — add "Run as Dynamic Workflow" composer action (`manual_dynamic_workflow_action.dart`, mirroring `manual_autopilot_action.dart`) wrapping the current message into a `run_workflow` call with auto-suggested `maxAgents` + cost-guardrail confirm sheet; add `/workflow <task>` (+ `/fanout` alias) to `slash_command_handler.dart`. Verify: action / `/workflow audit X` launches a run and shows the live tile; confirm sheet shows the `maxAgents` cap.
- [x] T-DW5: Build `DynamicWorkflowTile` polling `GET /v1/workflows/:id/progress` every 2s (reuse Autopilot status-strip pattern): render stage, progress bar (`workersDone/totalAgents`), OK/failed counts, elapsed, live tokens; collapse to one-line summary on finish. Client supplies its own validated `runId` before the blocking POST so it can poll immediately. Verify: a ≥20-worker run shows a moving bar; on completion the synthesized answer lands as an assistant message and the tile shows the summary.
- [x] T-DW6: Per-user defaults + cost guardrail settings tile "Dynamic Workflow defaults": decomposer/worker/synth model overrides, default `concurrency`, default + max `maxAgents` (clamp 1..110). Clamp server-side regardless of Lane A (LLM) or Lane B (user) request. Verify: setting maxAgents=10 caps an "audit 200 files" request to 10 workers; the LLM cannot exceed the ceiling by asking for more.
- [ ] T-DW7: Docs + catalog truth-source update — flip `GOCODE_FEATURE_CATALOG.md` Dynamic Workflows QUEUED→SHIPPED on completion and add a short `docs/` summary (key files + the shared-truth boundary) per the project-docs rule. Verify: catalog reflects accurate status; summary lists key files + the shared-truth boundary.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
