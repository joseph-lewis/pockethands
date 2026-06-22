# Ultracode Variant — Dynamic Workflows Behavior

## Summary

The `cc/claude-opus-4-8-ultracode` variant sends `effort:"xhigh"` to Anthropic's API (not `"ultracode"` directly) and injects a workflow-orchestration system prompt encouraging multi-step task decomposition and tool delegation.

## Implementation Details

### Transform Logic (Part B of patch)

In `apply-claude-effort.js`, the transform strips the `-ultracode` suffix and:

1. Maps it to `effort:"xhigh"` in `output_config` (the GA field Anthropic expects)
2. Injects this system prompt at the front of the messages array:

```
You are in workflow-orchestration mode with permission to delegate
subtasks to other agents/tools. Think step-by-step, break complex tasks
into smaller units, and leverage available tools (file write/execute/
web/browser/terminal) to complete each unit efficiently.
```

### Per-Model Constraint

`ultracode` is **Opus-4.8-only**. The `buildVariantEntries()` function explicitly skips it for all other base models via the filter `if (eff === 'ultracode' && base.id !== 'claude-opus-4-8') continue;`.

## Dynamic Workflows Behavior

### What Was Implemented

- **Effort level:** Maps to `xhigh` (200K token budget)
- **System prompt:** Workflow-orchestration encouragement
- **Tool delegation:** Explicit permission to delegate subtasks

### What Was NOT Verified (Pending Live Test)

This variant was implemented per PRD F4, but **live verification of Dynamic Workflows fan-out through 9Router was NOT performed** because it requires a valid API key and a multi-step coding task to observe actual tool delegation patterns.

The PRD accepts either outcome:
- **(a) True Dynamic Workflows:** Anthropic's workflow-orchestration mechanism actually fans out subtasks through 9Router's tool system
- **(b) Degraded to "xhigh + prompt only":** The system prompt encourages workflow behavior, but no actual fan-out occurs beyond what normal `xhigh` would do

### How to Verify

Run a live test with a valid API key:

```bash
export HOMER_9ROUTER_API_KEY=<your-key>
node /tmp/homer-OpenHandApp-iter022-test-ultracode-variant.js
```

The test script will:
1. Check that `cc/claude-opus-4-8-ultracode` exists in `/v1/models`
2. Submit a multi-step coding request
3. Observe whether:
   - Multiple tool calls are made (suggesting fan-out)
   - Subtasks are delegated across calls
   - The workflow prompt is reflected in reasoning

Then update this document with the empirical finding.

## Notes

- The transform injection happens at the **request body level** (in `e.messages`), not at the HTTP header level
- This is consistent with how `9router` passes messages to Anthropic (we've verified the message array path)
- The system prompt is **prepended** (`unshift`) so it comes before any user messages in the array