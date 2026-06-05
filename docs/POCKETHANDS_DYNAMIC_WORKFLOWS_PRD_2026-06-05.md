---
tags: [project-doc, openhandapp, gocode, dynamic-workflows, mcp, fan-out, autopilot, prd]
date: 2026-06-05
status: planned
issue: "GoCode — Dynamic Workflows (decompose → fan-out → synthesize) as a first-class hardening layer"
origin: "Operator question #13: 'Should we add dynamic workflows to GoCode as another automation layer? Will it know when to use it (automatically + when asked)? Is this overkill?'"
shared_truth: "claude-pty-bridge — workflows/engine.js + workflows/runWorkflow.js (algorithm), packages/workflow-mcp (@bigsms/claude-workflows, the shared MCP), POST /v1/workflows (bridge endpoint)"
---

# GoCode — Dynamic Workflows (Fan-Out Hardening Layer) Sub-PRD

> **Author convention.** Written for execution either by a human one-task-at-a-
> time OR as an Autopilot (Ralph) loop. Each task (T-DW1 … T-DWn) is independently
> shippable, has a verification step, and is ordered so the app is never left
> broken. Write long docs in ≤150-line batches.

---

## 0. The operator's question, answered honestly (READ FIRST)

The operator asked (verbatim, #13): *"Should we add dynamic workflows to our
GoCode hardness as another automation layer? Will it even know when to use it?
Automatically and when manually asked? Is this overkill?"* — and then pointed at
`/Users/bigsms/src/Projects/claude-pty-bridge`, asking for **"the same workflows
we built here — the same algorithm if possible, with one shared truth dir."**

**Verdict: NOT overkill — because the hard part is already built and is explicitly
designed to be shared.** This is the key finding from auditing `claude-pty-bridge`:

1. **The algorithm already exists and is battle-tested.** `workflows/engine.js` +
   `workflows/runWorkflow.js` implement a real **decompose → fan-out → synthesize**
   multi-agent pipeline: an ORCHESTRATOR/decomposer model splits a task into N
   independent subtasks, those FAN OUT as concurrent cheap-model (Haiku) WORKER
   agents — each with a fresh isolated context and an optional read/write/list/shell
   tool loop — and a SYNTH step merges the worker digests into one final answer.
   **Verified live at 110 concurrent agents** (`chunkedDecompose:true`, HTTP 200,
   ~289s) per `docs/DYNAMIC_WORKFLOWS.md`.
2. **It is ALREADY exposed as a shareable MCP for GoCode.** The package
   `@bigsms/claude-workflows` (`packages/workflow-mcp/`) is a stdio MCP server that
   gives "any MCP-capable agent (Cursor, Claude, OpenCode, **GoCode**, …) a
   `run_workflow` tool." Its README has a dedicated **"GoCode"** section telling us
   to point GoCode at `{"command":"npx","args":["-y","@bigsms/claude-workflows","mcp"]}`
   and that **GoCode reads the same creds file, so the endpoint/key stay local just
   like every other agent.** This IS the "one shared truth dir" the operator wants.
3. **So GoCode does NOT re-implement anything.** We do NOT port the engine, do NOT
   stand up our own orchestrator, do NOT fork the algorithm. We **consume the
   shared MCP** + add a thin, phone-native UX layer on top. The shared truth stays
   in `claude-pty-bridge`; GoCode is a client.

### "Will it know when to use it?" — yes, two lanes, both already match GoCode's grain

The operator's sharpest question. Answer: **the agent decides, the same way it
already decides everything else** — because `run_workflow` is just an MCP tool the
LLM can call. No brittle rules engine, no second decision-maker fighting the
router (that WAS the overkill risk, and we avoid it):

- **Automatically (LLM-aware, the chosen trigger model):** the workflow MCP is
  registered like any other tool, with a microagent/skill rule that tells the
  agent *"for a hard task that decomposes into many independent parallel pieces
  (audit every file, generate 100 checklist items, review N modules), prefer
  `run_workflow` to fan out cheap workers instead of grinding sequentially."*
  The agent picks it when the shape fits — exactly how it already picks Sentinel,
  Playwright, or git tools. This reuses GoCode's existing **microagent + skills
  router** machinery (`user_skills_router.py`, the Rules tab) — no new mechanism.
- **Manually (explicit):** a one-tap "Run as Dynamic Workflow" composer action +
  a `/workflow <task>` slash command (mirrors the existing `/autopilot` family in
  `slash_command_handler.dart`). User forces fan-out when they know the job is wide.

### Why this is ADDITIVE, not redundant with Autopilot

GoCode already has Autopilot (autonomous *sequential* loops) and message-to-PRD.
Dynamic Workflows is the **orthogonal axis**: Autopilot is *deep* (many sequential
steps, one agent, over time); Dynamic Workflows is *wide* (many shallow steps,
N agents, concurrently, in one shot). They compose — an Autopilot loop iteration
could itself call `run_workflow` for a wide sub-step. Different shape, different
job. That's why it's a genuine new capability, not a duplicate.

---

## 1. Problem statement (distilled)

Today GoCode's agent does hard, wide tasks **sequentially**: "audit all 40 files
for X," "generate 100 compliance controls," "review these 12 modules" each grind
one-at-a-time inside a single sandbox turn — slow, and they blow the single
agent's context. The operator already solved this on the AI2 bridge with a
fan-out engine that runs 50–110 cheap workers concurrently and returns only the
synthesized answer. **GoCode should be able to invoke that same engine** so a
phone-driven agent can harden/audit/generate at fan-out scale — using the
operator's own subscription-billed bridge, with the endpoint + key kept local.

Goals:
1. The GoCode agent can call `run_workflow` (decompose → fan-out → synth) as an
   MCP tool, both **automatically when the task shape fits** and **on explicit
   request** (one-tap action / `/workflow`).
2. **Zero algorithm duplication** — consume the shared `@bigsms/claude-workflows`
   MCP; the engine stays in `claude-pty-bridge`.
3. **Phone-native live progress** — surface the bridge's existing
   `GET /v1/workflows/:id/progress` (stage, totalAgents, workersDone/Ok, percent,
   tokens) as an in-app live tile, NOT a raw curl dump.
4. **Per-user isolation + key safety** preserved — the key never leaves the
   user's local creds path; the MCP refuses per-call endpoint overrides.

---

## 2. Current architecture — ground truth (audited 2026-06-05)

**In `claude-pty-bridge` (the shared truth — DO NOT modify from GoCode's repo):**

- `workflows/engine.js` — `bridgeCall` (retry + stall-aware backoff + per-call
  timeout + abort), `pmap` (bounded concurrency governor), `workerToolSpecs`
  (`read_file`/`write_file`/`list_dir`/`done`, optional `run_shell` behind
  `WORKFLOWS_ALLOW_SHELL=1`), `resolveWorkspace` (fail-closed allowlist
  `WORKFLOWS_WORKSPACE_ROOTS`), `confine` (path-escape guard).
- `workflows/runWorkflow.js` — `decompose` / `decomposeChunked` (>40 agents) /
  `runWorker` / `synthesize` + active-coordinator repair waves.
- `http-server.js` — `POST /v1/workflows` (blocking, returns `{runId, final,
  telemetry}`) + `GET /v1/workflows/:id/progress` (poll-based live status) +
  in-memory TTL-pruned `workflowRuns` registry + client-disconnect abort wiring.
- `packages/workflow-mcp/` → npm `@bigsms/claude-workflows`: stdio MCP exposing
  `run_workflow` + `workflow_progress`; creds in `~/.claude-workflows/credentials`
  (`0600`); installer wires Cursor/Claude/OpenCode; **README has a GoCode section.**
  The MCP **strips endpoint-ish fields from tool args** so a prompt-injected task
  cannot redirect the key (`src/client.js`).
- Default models: decomposer=Sonnet (fast planner), worker=Haiku (cheap/parallel),
  synthesizer=Sonnet. All via the bridge's subscription-billed PTY path (GOLDEN
  RULE: no `claude -p`, no API key, no stream-json).

**In GoCode (`pockethands/`) — what exists to build on:**

- **Bundled-MCP precedent.** GoCode already ships `@trygocode/notify` + `@trygocode/sync`
  as npx-based MCPs (see `app.dart`, `connect_agent_screen.dart`) and supports
  **transport-first Add-MCP / paste-JSON / remote-URL** (`mcp_paste_import_screen.dart`).
  A stdio `npx @bigsms/claude-workflows mcp` entry fits this path with zero new
  plumbing — it is NOT a per-user docker container (unlike Sentinel `sentinel.yml`).
- **MCP catalog.** `pockethands/mcp-catalog/*.yml` + `SCHEMA.md`. Catalog entries
  today are docker images; the workflows MCP is a **remote/stdio** entry, so it
  rides the transport-first Add-MCP lane rather than a docker catalog YAML (decided
  in §4, T-DW1).
- **Microagent/skills router.** `user_skills_router.py` + Rules tab + project
  microagents (`pockethands/.openhands/microagents/*.md`) — the LLM-aware trigger
  surface (§0). This is how the agent "knows when to use it."
- **Slash-command family.** `slash_command_handler.dart` parses `/autopilot*`
  client-side → typed API. A `/workflow` token slots in identically.
- **Live-status precedent.** Autopilot already polls `/ralph/progress` and renders
  a status strip (`ralph_composer_status_strip.dart`) — the live-workflow tile
  reuses that pattern against `/v1/workflows/:id/progress`.

---

## 3. Architecture & design decisions

### 3.1 One shared truth dir (the operator's explicit ask)

The algorithm has exactly **one** home: `claude-pty-bridge`. GoCode is a pure
consumer. Concretely:

- **Algorithm** → stays in `claude-pty-bridge/workflows/{engine,runWorkflow}.js`.
  GoCode's repo contains **no port, no copy, no fork** of it. If the engine
  improves (more agents, better chunking, structured digests), GoCode gets it for
  free the next time the bridge deploys — nothing to sync.
- **Wire contract** → the bridge's `POST /v1/workflows` + `GET /v1/workflows/:id/progress`.
  This is the shared interface. GoCode only ever speaks this contract.
- **Distribution** → the npm package `@bigsms/claude-workflows` (`packages/workflow-mcp/`).
  GoCode registers it as a bundled MCP, identical to how Cursor/Claude/OpenCode do.
  The package's installer + creds model + key-redaction are reused verbatim.
- **Creds** → `~/.claude-workflows/credentials` (`0600`). On the GoCode *server*
  side (the WSL box), this is a per-user creds path so each user's bridge
  endpoint/key stay isolated (§5 isolation). The key is **never** in GoCode's repo,
  never in a catalog YAML, never echoed (rule 2: secrets).

> **Why not re-expose the engine through GoCode's own server overlay?** Considered
> and rejected. Adding a `POST /api/v1/workflows` overlay to OpenHands would (a)
> duplicate the wire contract, (b) re-introduce the algorithm-sync burden the
> operator explicitly wants to avoid ("one shared truth dir"), and (c) couple
> GoCode's release cadence to bridge engine changes. The MCP-consumer model keeps
> the boundary clean: bridge owns the engine, GoCode owns the UX.

### 3.2 Trigger model — LLM-aware (operator's choice) + explicit

Per the operator's selection, workflows are **visible to the agent as a named tool**
so the LLM can invoke them when relevant, AND launchable explicitly. Two lanes:

**Lane A — LLM-aware auto-selection (the default magic).**
- `run_workflow` is registered in the user's MCP set. A bundled **microagent rule**
  (shipped with the MCP opt-in, mirroring `sentinel.yml`'s `bundled_rules`) tells
  the agent *when* to reach for it:

  > "When a task decomposes into many **independent** parallel pieces — auditing
  > every file in a tree, generating a large checklist/matrix (e.g. 100 controls),
  > reviewing N modules, or any 'do the same analysis across many items' shape —
  > prefer the `run_workflow` tool to fan out cheap workers instead of grinding
  > through them sequentially. Use a normal turn for small/sequential/stateful
  > work. The workers are isolated and cannot talk to each other, so only use it
  > when the subtasks are genuinely independent."

- This reuses GoCode's existing skills/microagent router — **no new decision
  engine.** The LLM is the router; the rule is just guidance, the same way the
  Sentinel rule guides the agent to call Sentinel after changes.
- This directly answers *"will it know when to use it?"*: yes, because the model
  that already decides every tool call decides this one too, with a clear rule.

**Lane B — explicit invocation (predictable, user-forced).**
- **Composer action** "Run as Dynamic Workflow" (a `manual_*` action mirroring
  `manual_autopilot_action.dart`) — one tap turns the current message into a
  `run_workflow` call with sensible defaults (`maxAgents` auto-suggested from task
  size; `concurrency` from a per-user setting).
- **Slash command** `/workflow <task>` (+ alias `/fanout`) parsed client-side in
  `slash_command_handler.dart`, dispatched to the MCP/bridge — mirrors `/autopilot`.

> **Why LLM-aware over explicit-only.** Explicit-only is the most predictable but
> misses the product's whole pitch ("type a vague ask, GoCode does the right
> thing"). Making the tool LLM-visible means a user can say *"audit every screen
> for accessibility issues"* and the agent fans out on its own — the a-ha moment.
> The microagent rule + worker-isolation caveat keep it from firing on
> ill-suited (sequential/stateful) tasks. Both lanes ship; the rule governs Lane A.

### 3.3 Phone-native live progress (NOT a curl dump)

Long fan-out runs (50–110 workers, minutes) need a live surface or they feel
hung on a phone. We reuse the Autopilot status pattern:

- On a `run_workflow` launch, GoCode captures the `runId` (the MCP/bridge contract
  lets the client supply its own validated `runId` *before* the blocking POST
  returns — §"Live progress without token streaming" in `DYNAMIC_WORKFLOWS.md`).
- A **live workflow tile** in the chat polls `GET /v1/workflows/:id/progress` every
  2s and renders: stage (decompose / fan-out / synth), a progress bar
  (`workersDone/totalAgents`), OK vs failed worker counts, elapsed, and live token
  burn (`tokensSoFar`). Tap to expand per-stage detail.
- **No token streaming** (the bridge's GOLDEN RULE bans it — those transports are
  API-billed). Poll-based only, exactly like the bridge's own dashboard.
- On completion the tile collapses to a one-line summary ("Fanned out 100 workers
  · 98 OK · 2 retried · 4m12s") and the **synthesized final answer** lands as a
  normal assistant message in the chat. Worker bodies never surface (by design —
  only the final answer leaves the engine).

### 3.4 Models & cost

- Defaults inherit the bridge's: decomposer=Sonnet, worker=Haiku, synth=Sonnet —
  all subscription-billed through the operator's bridge. GoCode does **not** meter
  this (consistent with "you own the economics").
- A per-user GoCode setting "Default Dynamic-Workflow models" can override
  decomposer/worker/synth + default `concurrency`/`maxAgents`, passed through as
  `run_workflow` args. Defaults are safe (concurrency 8, maxAgents auto from task).
- **Cost guardrail:** an explicit `maxAgents` cap (per-user setting, default 50,
  hard ceiling 110 to match the verified live ceiling) so a runaway decompose
  can't fan out thousands of workers. Surfaced in the launch confirm for Lane B
  and clamped server-side regardless of what the LLM requests in Lane A.

---

## 4. Task breakdown (each independently shippable + verifiable)

> Ordering keeps the app shippable at every step: register the MCP first (agent
> can use it via raw tool-call immediately), then layer UX, then polish.

### T-DW1 — Register `@bigsms/claude-workflows` as a bundled/opt-in MCP
- Add the MCP via the **transport-first / stdio** path (NOT a docker catalog YAML —
  it's a remote-bridge client, like `@trygocode/notify`). Entry:
  `{"command":"npx","args":["-y","@bigsms/claude-workflows","mcp"]}`.
- Surface it on the Global MCPs screen as an opt-in toggle ("Dynamic Workflows —
  fan out a hard task across many cheap workers on your bridge"). Reuse the
  existing opt-in/opt-out plumbing (`global_mcps_screen.dart`).
- **Verify:** with the MCP enabled and creds configured, the agent can call
  `run_workflow` from a chat turn and receives `{runId, final, telemetry}`; with
  creds missing it returns the package's clean "run config" error (not a crash).

### T-DW2 — Per-user creds wiring (endpoint + key stay local & isolated)
- On the GoCode server (WSL), provision each opt-in user's `~/.claude-workflows/credentials`
  (or `CLAUDE_WORKFLOWS_HOME` per-user path) so the MCP reaches the user's bridge
  with the user's key. Key never enters GoCode's repo, catalog, or logs (rule 2).
- Reuse the MCP's own guarantee that it **strips endpoint-ish fields from tool args**
  (no per-call endpoint override) — verify this holds in the GoCode-launched MCP.
- **Verify:** two users with different bridge keys each hit their own endpoint;
  user A's key is never visible to user B; `status` prints `••••(redacted)` only.

### T-DW3 — Bundled microagent rule (LLM-aware Lane A)
- Ship a microagent rule (attached on MCP opt-in, mirroring `sentinel.yml`
  `bundled_rules`) with the §3.2 guidance: when to prefer `run_workflow`, the
  worker-isolation caveat, and "small/sequential → normal turn."
- **Verify:** given *"audit every .dart file in lib/features for missing
  semantics labels,"* the agent chooses `run_workflow`; given *"rename this
  variable,"* it does NOT. (Eval as a prompt test, not a hard assertion.)

### T-DW4 — Explicit Lane B: composer action + `/workflow` slash command
- Add a "Run as Dynamic Workflow" composer action (`manual_dynamic_workflow_action.dart`,
  mirroring `manual_autopilot_action.dart`) that wraps the current message into a
  `run_workflow` call with an auto-suggested `maxAgents` + confirm sheet showing
  the cost guardrail (§3.4).
- Add `/workflow <task>` (+ `/fanout` alias) to `slash_command_handler.dart`.
- **Verify:** tapping the action / sending `/workflow audit X` launches a run and
  shows the live tile; the confirm sheet displays the `maxAgents` cap.

### T-DW5 — Live progress tile
- Build `DynamicWorkflowTile` polling `GET /v1/workflows/:id/progress` every 2s
  (reuse the Autopilot status-strip pattern). Render stage, progress bar,
  OK/failed counts, elapsed, live tokens. Collapse to a one-line summary on finish.
- Client supplies its own validated `runId` before the blocking POST returns so it
  can poll immediately (per the bridge contract).
- **Verify:** a ≥20-worker run shows a moving progress bar; on completion the
  synthesized answer lands as an assistant message and the tile shows the summary.

### T-DW6 — Per-user defaults + cost guardrail settings
- Settings tile "Dynamic Workflow defaults": decomposer/worker/synth model
  overrides, default `concurrency`, default + **max** `maxAgents` (clamp 1..110).
- Clamp server-side: regardless of what the LLM (Lane A) or user (Lane B) requests,
  `maxAgents` is capped to the per-user ceiling.
- **Verify:** setting maxAgents=10 caps an *"audit 200 files"* request to 10
  workers; the LLM cannot exceed the ceiling by asking for more.

### T-DW7 — Docs + catalog truth-source update
- Update `GOCODE_FEATURE_CATALOG.md` (flip from QUEUED→SHIPPED on completion) and
  add a short `docs/` summary per the project-docs rule.
- **Verify:** catalog reflects accurate status; summary lists key files + the
  shared-truth boundary.

---

## 5. Per-user isolation (non-negotiable — AGENTS.md rule 3)

- Each opt-in user gets their **own** creds (own bridge endpoint + key). No shared
  creds file. User A can never see user B's key, runs, or progress.
- The workflow MCP is a **remote client**, so there is no per-user docker container
  to isolate (unlike Sentinel) — isolation is at the creds + JWT layer. The
  `run_workflow` tool runs inside the user's existing JWT-isolated sandbox; its
  only outbound is to the user's own bridge endpoint.
- Live progress (`/v1/workflows/:id/progress`) is scoped by `runId`, which is
  per-run and per-user; GoCode never lists another user's runs.
- Do NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` for this feature; it inherits the
  existing multi-user gate.

## 6. Non-goals (do NOT build)

- **No re-implementation of the engine in GoCode.** The algorithm stays in
  `claude-pty-bridge`. If you find yourself porting `runWorkflow.js`, STOP.
- **No GoCode-side `POST /api/v1/workflows` overlay** (§3.1 rationale).
- **No token streaming** (bridge GOLDEN RULE) — poll-based progress only.
- **No peer-to-peer / shared-memory inter-worker comms** — the bridge deliberately
  makes workers isolated; GoCode does not change that. (See the "deliberate
  NON-GOAL" section in `claude-pty-bridge/docs/DYNAMIC_WORKFLOWS.md`.)
- **No generic visual workflow/DAG builder.** This is fan-out-on-a-task, not n8n.
  A drag-the-boxes workflow editor was the original "overkill" risk and is
  explicitly out of scope.
- **No metering of workflow token cost** — consistent with BYO-key economics.
- **No auto-firing on events** (on-push/on-schedule). Lane A is LLM-chosen
  per-turn; there is no cron/webhook trigger (that brittleness was the other
  "overkill" failure mode). If ever wanted, it gets its own future PRD.

## 7. Verification / acceptance (end-to-end)

1. Enable the MCP + configure creds → agent calls `run_workflow`, gets a synthesized
   answer; live tile tracks ≥20 workers to completion.
2. Lane A: a wide independent task auto-selects `run_workflow`; a small/sequential
   task does not.
3. Lane B: composer action + `/workflow` both launch runs with the cost-cap confirm.
4. Isolation: two users, two keys, no cross-visibility; keys redacted everywhere.
5. Guardrail: `maxAgents` ceiling clamps both LLM- and user-requested runs.
6. No algorithm code was added to `pockethands/` (grep confirms the engine lives
   only in `claude-pty-bridge`).

## 8. Open questions (resolve during build, don't block)

- **Creds provisioning UX:** does the user paste their bridge endpoint+key in a
  GoCode settings screen (which then writes the server-side per-user creds), or is
  it provisioned out-of-band by the operator? Lean: a settings screen, key stored
  in secure storage, written to the per-user creds path server-side — never in the
  repo. Decide in T-DW2.
- **Default `maxAgents` per task size:** start conservative (auto-suggest = clamp(
  estimated_subtasks, 1, perUserCeiling)); tune from telemetry.
- **Marketing name:** internal "Dynamic Workflows"; user-facing could be
  **"Fan-Out"** or **"Swarm"** (decide with the brand list — keep it distinct from
  "Autopilot").
