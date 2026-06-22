---
tags: [project-doc, pockethands, 9router, claude, effort-levels, bugfix]
date: 2026-06-23
status: complete
---
# 9Router Claude `-xhigh` Effort Variant: Tool-Loop Stream-Stall Fix

## Summary
The Claude effort variants we added to 9Router (`cc/claude-opus-4-8-xhigh`,
`-max`, `-ultracode`, etc.) worked for the first turn or two but **collapsed with
a 6-minute `stream stall timeout` the moment real multi-turn tool use kicked in**.
The base model (`cc/claude-opus-4-8`) never stalled. Root cause: our Part-B
thinking-block injection violated two hard Anthropic extended-thinking rules. Fixed
by adding two runtime guards to the injected splice and bumping the patch sentinel
B2→B3 so the (idempotent) patcher re-applies over the already-deployed chunk.

## Symptom (from live logs)
On the WSL host, `C:\9router-patches\nssm-out.log` showed:
```
[STREAM] CLAUDE | claude-opus-4-8 | 7400ms  | complete            <- first short turn OK
[STREAM] CLAUDE | claude-opus-4-8 | 5255ms  | complete
[STREAM] CLAUDE | claude-opus-4-8 | 363515ms | error: stream stall timeout   <- collapse
```
The model id always logs as the stripped base (`claude-opus-4-8`) because Part B
strips the `-xhigh` suffix off `Z` *before* the routing/log lines — so the log alone
can't distinguish base vs variant. The distinguishing factor is the injected
`thinking` block.

## Root Cause — two violated Anthropic constraints
The injection point in `6379.js` operates on the **OpenAI-format** request body `a`
(it carries `max_tokens` / `max_completion_tokens` and OpenAI `messages` with
`tool_calls`; 9Router converts OpenAI→Claude *downstream*). Our old splice did:
```js
if(__cb>0) a = {...a, thinking:{type:"enabled", budget_tokens:__cb}}  // xhigh => 32768
```
This breaks two rules (confirmed against platform.claude.com extended-thinking docs):

- **(R1) `budget_tokens` MUST be `< max_tokens`.** We set `budget=32768`
  unconditionally. If the client sent a smaller or absent `max_tokens`, the request
  is invalid → the stream opens then stalls.
- **(R2) Thinking blocks must be preserved across a tool-use loop.** During tool
  use, the assistant's prior `thinking` blocks (with their `signature`) must be
  returned unmodified on subsequent turns. The OpenAI message format has **no
  thinking-block concept**, so once a `tool_use` loop is in the history, the
  OpenAI→Claude conversion produces an assistant turn missing its required leading
  thinking block → invalid turn structure → stall. The base model works precisely
  because it never enables thinking, so it has no continuity requirement.

## The Fix
Two guards added to `CC_THINKING_REPLACEMENT` (Splice 2), both cc-only (gated on
`__ceff`, which is `null` for every non-Claude provider) and never clobbering an
explicit inbound `thinking` block:

- **(R2) NARROW mid-tool-loop guard `__tl`:** inspect only the **last non-system
  message** in `a.messages`. If it is a `role:"tool"` result (assistant turn still
  in flight) OR an `assistant` message still holding `tool_calls` (awaiting
  results), the conversation is currently mid-tool-loop → **skip thinking** and fall
  back to plain pass-through (the verified-working base path). A *completed* tool
  turn followed by a fresh user message is a NEW turn → thinking is enabled normally.
  **Why narrow matters (Sentinel medium finding):** an initial implementation used
  `a.messages.some(...)` over the WHOLE history, which permanently disabled thinking
  for every later turn of any conversation that ever touched a tool — i.e. it
  silently downgraded `-xhigh` in basically every agent session. The narrow
  last-message check fixes only the genuinely dangerous in-flight state.
- **(R1) budget<max guard:** when enabling thinking, read
  `a.max_tokens || a.max_completion_tokens`; if it is not strictly greater than the
  budget, raise it to `budget + 8192` (headroom for both the thinking budget and a
  real visible answer). Also mirrors into `max_completion_tokens` if that field is
  the one present.

A `[CLAUDE-EFFORT]` `console.log` diagnostic fires on each path (skip vs enabled,
with `effort`/`budget`/`max_tokens`/`raised=` fields), try/catch-wrapped so it can
never break the request — so the next "-xhigh still misbehaves" report is triageable
straight from `nssm-out.log`.

`ultracode`'s workflow-permission system message is intentionally kept
**independent of thinking** — it is still prepended even mid-tool-loop.

## Key Files
- `pockethands/9router-patches/apply-claude-effort.js` — `SENTINEL_B` bumped
  `B2`→`B3`; `CC_THINKING_REPLACEMENT` rewritten with the `__tl` + budget guards.
- `pockethands/9router-patches/test/patch.test.js` — new **Test 4b** runtime-guard
  suite (evaluates the injected snippet as a `Function` over synthetic OpenAI
  bodies). 128 assertions, 0 failures.

## Why bump the sentinel (B2→B3)?
The patcher is idempotent: a run is a no-op when `SENTINEL_B` is already present. The
live chunk had B2, so leaving the sentinel unchanged would have left the **old,
broken** splice in place. Bumping to B3 forces re-application.

## Deploy notes (important gotcha)
There was **no stock `6379.js` backup** on the box (the only patch-backup contained
just the client UI chunk). Because the patcher's `split(ANCHOR).join(REPLACEMENT)`
would double-inject over an already-patched chunk, we had to restore stock first:
1. Reconstructed stock `6379.js` by **deterministically reversing both B2 splices**
   from the live file (remove the `__ceff` strip block and the thinking block,
   restoring the stock continuations `,_=Q||` and `if(R?.mode`).
2. `node --check` confirmed both stock and re-patched chunks are valid.
3. Uploaded stock chunk + updated patcher; ran patcher (`transform 6379.js: patched`,
   exit 0); restarted the `9Router` NSSM service.
4. Post-restart verification: exactly **1** B3 sentinel + **1** `__ceff` block (the
   `launcher.cmd` re-run was a clean no-op, no duplication), service `RUNNING`,
   `/v1/models` returns `401` (auth-gated, healthy).

## Verification / follow-up
- Local: 128 test assertions pass, incl. C4 which reproduces the exact bug scenario
  (assistant `tool_calls` in history → thinking correctly skipped).
- Live end-to-end multi-turn tool test should be run from the user's goCode/Cursor
  client (which has the API key configured) against `cc/claude-opus-4-8-xhigh`.

## Dependencies / Side Effects
- The base `cc/claude-opus-4-8` path is unchanged (it never had thinking injected).
- All non-Claude providers are unaffected (`__ceff === null` → no-op).
- If 9Router is updated, re-run the patcher; the B3 sentinel keeps it idempotent.
