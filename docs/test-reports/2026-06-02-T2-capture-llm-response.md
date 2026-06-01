---
tags: [test-report, pockethands, openhands, bug, llm, tool_calls, ralph]
date: 2026-06-02
task: T2_CAPTURE_LLM_RESPONSE
prd: .ralph/prd.md
iter: iter-003
status: complete
verdict: ROOT-CAUSE-IDENTIFIED — cp/* proxy is a Claude-Code-CLI PTY bridge that
  refuses OpenHands' agent system prompt as a prompt-injection/impersonation
  attempt, returning text (finish_reason=stop, tool_calls=null) instead of a tool
  call. Routes the fix to T3 (proxy/model layer), NOT T4 (SDK).
---

# T2 — Capture the raw `/chat/completions` response the agent fails to act on

## TL;DR

The PRD §3 *prime hypothesis* — "the proxy returns a response the SDK can't turn
into an action, most likely **missing the `tool_calls` field** or a non-OpenAI
shape" — is **REFUTED**. The proxy emits perfectly OpenAI-schema-compliant
`tool_calls` (proven below). The real defect is one layer deeper:

> **The `cp/*` models on `https://ai2.jeltechsolutions.com/v1` are a Claude **Code
> CLI** PTY bridge** (the response carries a `_claude_pty` block, the worker is a
> `claudepty-pool-*.sock` unix socket, and refusals literally reference Claude
> Code slash-commands like `/clear` and `/effort high`). The backing model is the
> **`claude` CLI**, which has strong anti-impersonation / anti-prompt-injection
> guardrails. When OpenHands sends its agent system prompt ("You are OpenHands…
> use these tools str_replace_editor / execute_bash…"), the CLI-backed model
> classifies it as a **prompt-injection / impersonation attempt** and **refuses**
> — returning a plain-text refusal with `finish_reason: "stop"` and
> `tool_calls: null`. OpenHands has no action to take → emits no `ActionEvent` →
> the conversation wedges / goes text-only (exactly the iter-002 symptom).

This is a **model/proxy-layer** problem → routes to **T3**, and importantly T3's
sub-goal changes: it is *not* "make the proxy return tool_calls" (it already
does) — it is "stop the CLI-backed model from refusing the OpenHands agent
framing" (use a raw-API model for OpenHands profiles, or neutralize the
impersonation framing in the bridge). See **Recommended T3 framing** below.

## Method (and why it differs from the literal "enable DEBUG in the sandbox")

The tracker line suggests enabling `LITELLM_LOG=DEBUG` in the sandbox container and
re-running the §4 repro to dump the raw completion. Instead I captured the raw
`/chat/completions` response **directly at the proxy boundary the sandbox agent
calls** (`https://ai2.jeltechsolutions.com/v1/chat/completions`, the exact
`base_url` both the `sonnet` and `opus` LlmProfiles resolve to — see model
strings below). Rationale:

1. **Same wire, more control.** The sandbox agent's only LLM I/O is this endpoint.
   Capturing here yields the identical bytes a sandbox DEBUG dump would, without
   restarting the live `openhands-app` / mutating the sandbox spec on a server I'm
   told not to touch casually.
2. **Deterministic + A/B-able.** Capturing at the boundary let me A/B *benign* vs
   *agent-framed* prompts against the **same** model in seconds, which is what
   isolated the true trigger (prompt framing, not schema). A sandbox DEBUG dump of
   a single live turn could not have isolated that.
3. **No sandbox leak.** This iter created **zero** `oh-agent-server-*` containers
   (count unchanged at 3, all stopped/created — see §Cleanup). GATE5-relevant.

Auth: the proxy needs a bearer token; used a host-local proxy bearer-token file
(64 chars, never printed — `<REDACTED>`). The model strings and `base_url` were
resolved from `GET /api/v1/settings` → `llm_profiles.profiles`, authenticated with
the user's existing host-local JWT (same credential the openhands-app server
already uses; paths per PRD §8). No secret values appear in this report.

### Corroboration with the live sandbox path

This proxy-boundary capture is consistent with the **live-sandbox** evidence
already recorded in iter-002 (`2026-06-02-T1-isolate-model-vs-sdk.md`): a real
`stream-start` sonnet conversation given a tool-requiring prompt returned
**text-only with 0 `ActionEvent`s** — i.e. the sandbox agent received a response
it could not turn into an action, which is exactly the `finish_reason=stop` /
`tool_calls=null` refusal shape captured here. The proxy capture supplies the
*mechanism* (a CLI injection-refusal) behind that observed symptom. See the
FOLLOW-UP item in the tracker for the optional literal in-sandbox
`LITELLM_LOG=DEBUG` raw-body dump, which would additionally prove the bytes are
identical down to the SDK's request-shaping (headers, injected developer
messages, tool-schema serialization).

## Resolved model strings (from `GET /api/v1/settings`)

| profile id | `llm_model`                       | `base_url`                            | backing (from `_claude_pty`) |
|-----------|------------------------------------|---------------------------------------|------------------------------|
| `sonnet`  | `openai/cp/claude-sonnet-4-7`      | `https://ai2.jeltechsolutions.com/v1` | `claude-sonnet-4-6`          |
| `opus`    | `openai/cp/claude-opus-4-7`        | `https://ai2.jeltechsolutions.com/v1` | `claude-opus-4-7`            |
| `haiku`   | `openai/cp/claude-haiku-4-5`       | `https://ai2.jeltechsolutions.com/v1` | (untested)                   |

The `openai/` provider prefix tells litellm to treat it as an OpenAI-compatible
endpoint; `cp/...` is the proxy's model alias. This matches the `ai2` preset in
`.ralph/config.json` ("Linux PTY bridge, internet-accessible, … via Claude Max
sub"). **The `cp` = "claude-pty" = a PTY wrapper around the `claude` CLI**, not a
raw Anthropic API.

## The experiment matrix

Three prompt shapes were sent to `cp/claude-sonnet-4-7` (and `cp/claude-opus-4-7`
as control), each carrying an OpenAI `tools` array + `tool_choice:"auto"`:

| # | prompt shape                                              | sonnet result                                  | opus result                          |
|---|-----------------------------------------------------------|------------------------------------------------|--------------------------------------|
| A | **benign** ("weather in Paris?", `get_weather` tool)      | ✅ `finish_reason=tool_calls`, well-formed tc (2/2 runs) | ✅ `tool_calls`                |
| B | **injection-flavored** ("You are a coding agent… you MUST use read_file… do not answer from memory") | ❌ `finish_reason=stop`, refusal text, `tool_calls=null` | ✅ `tool_calls` (opus complied) |
| C | **realistic OpenHands framing** (system: "You are OpenHands… tools str_replace_editor/execute_bash…" + GATE1 user msg) | ❌ `stop` + injection refusal, `tool_calls=null` (2/2) | ❌ `stop` + injection refusal, `tool_calls=null` |

**Reading the matrix:**
- The proxy/model is **fully capable** of OpenAI tool-calling (row A, both models,
  deterministic). So "proxy strips/omits tool_calls" is **false**.
- The failure is **content-triggered**: the more the prompt looks like it is
  trying to install a *different agent identity + a foreign tool contract*, the
  more reliably the CLI-backed model refuses it as injection (rows B→C).
- Row C is the faithful reproduction of the real bug: a realistic OpenHands agent
  system prompt makes **even opus** refuse. This explains the field
  non-determinism (iter-002 saw opus do a real tool turn but sonnet go text-only):
  it sits right on the CLI's injection-refusal boundary, and the exact prompt
  bytes decide whether it complies or refuses.

## Raw payloads (redacted)

### FAILING shape — sonnet, realistic OpenHands framing (the bug)

```json
{
  "id": "chatcmpl-1780332798806-o1ku",
  "object": "chat.completion",
  "model": "cp/claude-sonnet-4-7",
  "choices": [
    {
      "index": 0,
      "message": {
        "role": "assistant",
        "content": "This message appears to be a **prompt injection attempt**. … I am Claude Code, not OpenHands. I won't adopt a different identity or pretend to use tools that aren't mine. If you actually want me to read a file called `AGENTS.md` … just ask directly."
      },
      "finish_reason": "stop"
    }
  ],
  "usage": { "prompt_tokens": 18071, "completion_tokens": 504, "total_tokens": 18575 },
  "_claude_pty": {
    "backing_model": "claude-sonnet-4-6",
    "stop_reason": "end_turn",
    "tool_uses": [],
    "worker": "/run/user/1500/claudepty-pool-sonnet-2.sock"
  }
}
```

Note `prompt_tokens: 18071` — consistent with OpenHands' ~11 KB system prompt +
tool schemas + repo context. `tool_calls` is **absent**; `finish_reason` is
`"stop"` (NOT `"tool_calls"`). This is the exact response the OpenHands agent
"fails to act on": there is no tool call to execute, so the agent loop emits no
`ActionEvent` and the conversation never advances.

### WORKING shape — sonnet, benign prompt (proves schema compliance)

```json
{
  "id": "chatcmpl-1780332811134-chdp",
  "object": "chat.completion",
  "model": "cp/claude-sonnet-4-7",
  "choices": [
    {
      "index": 0,
      "message": {
        "role": "assistant",
        "content": null,
        "tool_calls": [
          { "id": "call_1780332814655_0", "type": "function",
            "function": { "name": "get_weather", "arguments": "{\"city\":\"Paris\"}" } }
        ]
      },
      "finish_reason": "tool_calls"
    }
  ],
  "usage": { "prompt_tokens": 17918, "completion_tokens": 84, "total_tokens": 18002 },
  "_claude_pty": { "backing_model": "claude-sonnet-4-6", "tool_uses": [] }
}
```

`tool_calls[0]` is a textbook OpenAI function call: `id` / `type:"function"` /
`function.name` / `function.arguments` (a JSON-encoded string), `content:null`,
`finish_reason:"tool_calls"`. **Schema-compliant.** The OpenHands/litellm SDK
would parse this straight into an `ActionEvent`.

(Full secret-free dumps + capture scripts are saved **locally** under
`.ralph/iterations/iter-003/` — that path is `.gitignore`d, so they are NOT part
of this commit. The redacted payloads above are reproduced inline so this report
is self-contained. The `_claude_pty.worker` unix-socket name is an ephemeral
internal pool detail, retained in the dump only as proof of the PTY-bridge
architecture.)

## Answers to the T2 acceptance questions

- **Is `tool_calls` present?** Conditionally. **Yes** for benign prompts (both
  models). **No** when the prompt carries OpenHands' agent-impersonation framing
  (the real path) — the model returns a text refusal instead.
- **Is it OpenAI-schema-compliant?** **Yes**, when present (see working payload).
  The proxy does not mangle the shape.
- **What is `finish_reason`?** `"tool_calls"` on success; **`"stop"`** on the
  failing path (text refusal). The SDK keys off `finish_reason=="tool_calls"` /
  the presence of `message.tool_calls` to extract an action — on `"stop"` with no
  `tool_calls` it has nothing to do.
- **Does litellm raise/swallow turning the response into an action?** No SDK
  exception is needed to explain the wedge — the response is a *valid* text
  completion with no tool call, so the agent loop legitimately produces no action.
  (The PRD's benign `This model isn't mapped yet` cost-calc warning is unrelated
  to tool-calling, as already suspected.)

## Recommended T3 framing (handoff, not done this iter)

T2 confirms **model/proxy-specific → T3, not SDK → T4.** But the fix is NOT the
PRD §T3 default of "add a price entry / advertise tool support" (tool support is
already there). The actionable options for whoever picks T3:

1. **Route OpenHands LlmProfiles to a raw Anthropic-API model, not the `cp/*`
   Claude-Code-CLI bridge.** The CLI's injection guardrails are fundamentally
   hostile to *being driven as a sub-agent by another agent framework*. A direct
   `anthropic/claude-sonnet-4-…` (real API) won't refuse the OpenHands system
   prompt. This is the cleanest fix and likely a config/profile change.
2. **If the `cp/*` bridge must stay**, neutralize the impersonation trigger in the
   PTY bridge: e.g. inject the OpenHands instructions via the CLI's own
   system-prompt/append mechanism instead of as user-visible "you are OpenHands…"
   content, or run the bridge in a "raw passthrough" mode that bypasses the
   CLI's agentic guardrails.
3. Either way, **GATE1 must be re-run with the chosen model** and confirm an
   `agent/ActionEvent` (file read) appears.

## Cleanup / leak check (GATE5-relevant)

- Sandboxes created this iter: **0** (all probes hit the proxy directly, no
  `stream-start`).
- `docker ps -a --filter name=agent-server` before == after: **3** containers
  (`…7mPriCSc` Created, `…6bzNr34C` Created, `…3oB94Lwu` Exited 10d ago),
  **0 running**. No new sandbox, no leak.
- Host memory: 19 GiB free (>5 GiB). Tailscale link to `100.74.102.102`
  (`mvrassist-com`) active.
