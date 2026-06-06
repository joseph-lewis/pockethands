---
tags: [project-doc, pockethands, gocode, dynamic-workflows, mcp, fan-out, autopilot, summary, shipped]
date: 2026-06-06
status: shipped
purpose: "Shipped-pipeline summary for Dynamic Workflows (Fan-Out hardening layer) — GoCode consumes the shared @bigsms/claude-workflows MCP to fan a wide task out across 50–110 cheap worker agents (decompose → fan-out → synthesize). Covers the two trigger lanes, the live progress tile, the per-user cred/cost isolation, and the shared-truth boundary. Companion to the PRD (POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md)."
---

# Dynamic Workflows (Fan-Out Hardening Layer) — Shipped Summary

> **What shipped.** GoCode can now hand a hard, **wide** task (audit every file,
> generate a 100-item checklist, review N modules) to the shared
> `@bigsms/claude-workflows` MCP, which **fans out 50–110 cheap worker agents
> concurrently** on the user's own bridge — decompose → fan-out → synthesize — and
> returns one merged answer, with an in-app **live progress tile**. Two trigger
> lanes (LLM-aware + explicit), per-user cred isolation, and a `maxAgents` cost
> guardrail. **Zero algorithm duplication** — the engine stays in `claude-pty-bridge`.
>
> This is the engineering summary of what landed. The design rationale lives in
> `POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md`; the marketing framing is
> feature-catalog item in `GOCODE_FEATURE_CATALOG.md` §12.

---

## 1. The one-line story

You type *"audit every screen for accessibility issues."* Instead of grinding
through them one-at-a-time inside a single sandbox turn, GoCode's agent reaches for
the `run_workflow` tool, fans the job out across dozens of cheap Haiku workers on
**your** bridge, watches a live tile fill up, and drops the synthesized answer back
in the chat. Wide and concurrent — the orthogonal axis to Autopilot's deep/sequential
loop, and they compose.

## 2. The shared-truth boundary (the operator's explicit ask)

The algorithm has exactly **one** home and GoCode is a pure consumer — nothing is
ported, copied, or forked into this repo (PRD §3.1, §6 non-goal):

```
┌────────────────────────────────┐         ┌──────────────────────────────────┐
│  claude-pty-bridge (SHARED TRUTH)│  wire   │  GoCode (pockethands/) — CLIENT   │
│  • workflows/engine.js          │ contract│  • registers the MCP (opt-in)     │
│  • workflows/runWorkflow.js     │◀───────▶│  • per-user creds + cost clamp    │
│  • POST /v1/workflows           │  POST + │  • microagent rule (Lane A)       │
│  • GET /v1/workflows/:id/progress│  GET    │  • composer action + /workflow    │
│  • @bigsms/claude-workflows MCP │  poll   │  • DynamicWorkflowTile (live poll)│
└────────────────────────────────┘         └──────────────────────────────────┘
        owns the engine                            owns the phone-native UX
```

- **Algorithm** → stays in `claude-pty-bridge/workflows/{engine,runWorkflow}.js`.
  GoCode's repo contains **no port** of it; engine improvements arrive for free on
  the next bridge deploy.
- **Wire contract** → the bridge's `POST /v1/workflows` (blocking, returns
  `{runId, final, telemetry}`) + `GET /v1/workflows/:id/progress` (poll-based live
  status). GoCode only ever speaks this contract.
- **Distribution** → the npm package `@bigsms/claude-workflows`, registered as a
  transport-first stdio MCP (`npx -y @bigsms/claude-workflows mcp`), exactly how
  Cursor/Claude/OpenCode register it. No GoCode-side `POST /api/v1/workflows`
  overlay (rejected in §3.1 to avoid re-introducing the algorithm-sync burden).
- **Creds** → `~/.claude-workflows/credentials` (`0600`), per-user on the server.
  The key is never in the repo, never in a catalog YAML, never logged; the MCP
  strips endpoint-ish tool args so a prompt-injected task can't redirect the key.

## 3. What landed, by surface (T-DW1 … T-DW6)

### MCP registration + opt-in (T-DW1)
- Registered `@bigsms/claude-workflows` via the **transport-first / stdio** path
  (NOT a docker catalog YAML — it's a remote-bridge client, like `@trygocode/notify`):
  `{"command":"npx","args":["-y","@bigsms/claude-workflows","mcp"]}`. Surfaced as an
  opt-in toggle on the Global MCPs screen with an opt-out confirm dialog.

### Per-user creds wiring + key safety (T-DW2)
- A per-user bridge-creds client (service + settings screen): each opt-in user
  configures their own bridge endpoint + key, written to the per-user
  `~/.claude-workflows/credentials` path server-side and held in secure storage on
  the client. JWT-scoped; key redacted (`••••`) everywhere it surfaces. Two users →
  two endpoints, no cross-visibility.

### LLM-aware Lane A — bundled microagent rule (T-DW3)
- Ships `mcp-catalog/rules/claude-workflows.md` (attached on MCP opt-in, mirroring
  the `sentinel.yml` `bundled_rules` pattern) with §3.2 guidance: prefer
  `run_workflow` for many **independent** parallel pieces; the worker-isolation
  caveat; "small/sequential/stateful → normal turn." The LLM is the router — no new
  decision engine.

### Explicit Lane B — composer action + slash commands (T-DW4)
- "Run as Dynamic Workflow" composer action (`manual_dynamic_workflow_action.dart`,
  mirroring `manual_autopilot_action.dart`) wraps the current message into a
  `run_workflow` call with an auto-suggested `maxAgents` + a cost-guardrail confirm
  sheet. `/workflow <task>` (+ `/fanout` alias) added to `slash_command_handler.dart`.

### Live progress tile (T-DW5)
- `DynamicWorkflowTile` polls `GET /v1/workflows/:id/progress` every 2s (reusing the
  Autopilot status-strip pattern): renders stage (decompose / fan-out / synth), a
  progress bar (`workersDone/totalAgents`), OK/failed counts, elapsed, and live token
  burn; collapses to a one-line summary on finish. The client supplies its own
  validated `runId` **before** the blocking POST returns so it can poll immediately.
  No token streaming (bridge GOLDEN RULE) — poll-based only.

### Per-user defaults + cost guardrail (T-DW6)
- "Dynamic Workflow defaults" settings tile: decomposer/worker/synth model
  overrides, default `concurrency`, and default + **max** `maxAgents`. All
  `maxAgents` numbers are clamped client-side into the valid `[1, 110]` band before
  hitting the per-user route; the **hard** clamp lives on the bridge/MCP (out of
  this repo per §6) so the LLM (Lane A) cannot exceed the per-user ceiling by asking
  for more.

## 4. Key files

**App (`pockethands/lib/...`):**
- `features/settings/global_mcps_screen.dart` — opt-in toggle + rule attachment.
- `features/settings/mcp_optout_confirm_dialog.dart` — opt-out confirm.
- `features/settings/claude_workflows_creds_service.dart` / `claude_workflows_creds_screen.dart` — per-user bridge creds.
- `features/settings/dynamic_workflow_defaults_service.dart` / `dynamic_workflow_defaults_screen.dart` — model overrides, concurrency, `maxAgents` clamp.
- `features/conversations/manual_dynamic_workflow_action.dart` — Lane B composer action.
- `features/conversations/dynamic_workflow_tile.dart` + `services/dynamic_workflow_progress.dart` — live progress tile + 2s poller.
- `services/slash_command_handler.dart` — `/workflow` + `/fanout`.
- `app.dart`, `features/conversations/chat_screen.dart` — wiring.

**Rule:**
- `pockethands/mcp-catalog/rules/claude-workflows.md` — bundled Lane-A microagent rule.

**Shared truth (NOT in this repo — `claude-pty-bridge`):**
- `workflows/engine.js`, `workflows/runWorkflow.js`, `http-server.js`
  (`POST /v1/workflows` + `GET /v1/workflows/:id/progress`), `packages/workflow-mcp/`
  (`@bigsms/claude-workflows`).

## 5. Testing

Flutter widget/unit tests landed alongside each task:
- `test/global_mcps_screen_test.dart`, `test/mcp_optout_confirm_dialog_test.dart` (T-DW1)
- `test/claude_workflows_creds_test.dart` (T-DW2)
- `test/features/settings/dynamic_workflow_defaults_service_test.dart` — `maxAgents` clamp band (T-DW6)
- `test/features/conversations/manual_dynamic_workflow_action_test.dart`, `test/slash_command_handler_test.dart` (T-DW4)
- `test/features/conversations/dynamic_workflow_tile_test.dart` (T-DW5)

The bundled-rule trigger behavior (T-DW3) is a prompt-eval expectation, not a hard
assertion (wide independent task → `run_workflow`; "rename this variable" → not).

## 6. Per-user isolation invariants (preserved)

- Each opt-in user gets their **own** creds (own bridge endpoint + key) — no shared
  creds file; A can never see B's key, runs, or progress.
- The MCP is a remote client, so there is **no per-user docker container** to
  isolate (unlike Sentinel) — isolation is at the creds + JWT layer; `run_workflow`
  runs inside the user's existing JWT-isolated sandbox, outbound only to the user's
  own bridge.
- Live progress is scoped by `runId` (per-run, per-user); GoCode never lists another
  user's runs. `OPENHANDS_ALLOWED_GITHUB_LOGINS` was NOT widened.

---

## Cross-references

- **PRD:** `POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md`
- **Feature catalog:** `GOCODE_FEATURE_CATALOG.md` §12 (now ✅ SHIPPED)
- **Shared truth:** `claude-pty-bridge` — `workflows/{engine,runWorkflow}.js`, `POST /v1/workflows`, `packages/workflow-mcp` (`@bigsms/claude-workflows`)
- **Bundled rule:** `pockethands/mcp-catalog/rules/claude-workflows.md`
