---
name: mcp-claude-workflows
type: knowledge
triggers: ["workflow", "fanout", "fan out", "fan-out", "run_workflow", "dynamic workflow", "audit every", "audit all", "across all", "all files", "every file", "in parallel", "swarm"]
agent: CodeActAgent
---

# Dynamic Workflows — fan a wide task out across many cheap workers (bundled MCP rule)

This rule ships with the `claude-workflows` global MCP (Dynamic Workflows). It is
attached automatically when you opt into Dynamic Workflows and removed when you
opt out, so it is only present while the `run_workflow` tool is actually
available to you.

`run_workflow` calls the user's own bridge to **decompose → fan-out → synthesize**:
a planner splits a task into N independent subtasks, those fan out as concurrent
cheap-model (Haiku) workers — each in a fresh isolated context — and a synth step
merges their digests into one final answer. Only the synthesized answer comes
back; the worker bodies never surface.

## When to prefer `run_workflow`

Reach for it when a task decomposes into **many independent parallel pieces** —
the same analysis repeated across many items — instead of grinding through them
sequentially in one turn. Good shapes:

- Auditing every file in a tree ("audit every `.dart` file in `lib/features` for
  missing semantics labels").
- Generating a large checklist / matrix (e.g. 100 compliance controls).
- Reviewing N modules / screens with the same lens ("review all 12 feature
  modules for unhandled errors").
- Any "do the same independent analysis across many items" job that would
  otherwise blow a single turn's context or take many sequential passes.

## When to use a normal turn instead (do NOT fan out)

- **Small or single-target work.** "Rename this variable", "fix this one bug",
  "explain this function" — a normal turn is faster and cheaper. Fanning out a
  one-item task is pure overhead.
- **Sequential / stateful work.** Steps that depend on each other's output (a
  migration, a refactor where step 2 needs step 1's result, anything where order
  matters) must stay in one turn. The fan-out engine can't thread state between
  steps.
- **Work that needs shared memory between pieces.** The workers are isolated and
  **cannot talk to each other** — only use `run_workflow` when the subtasks are
  genuinely independent. If piece B needs to see what piece A found, do not fan out.

## How to call it

- Pass the wide task as the workflow goal. Let the planner decompose it; you do
  not pre-split the subtasks yourself.
- Respect the per-user `maxAgents` ceiling — the bridge clamps the worker count
  server-side regardless of what you request, so do not try to exceed it.
- The run is poll-based and may take minutes for a large fan-out; that is normal.
  The synthesized answer is what you act on.

## This is additive to Autopilot

Autopilot is *deep* (many sequential steps, one agent, over time). Dynamic
Workflows is *wide* (many shallow independent steps, N agents, concurrently, in
one shot). Different shape, different job — pick the one the task's grain fits.
