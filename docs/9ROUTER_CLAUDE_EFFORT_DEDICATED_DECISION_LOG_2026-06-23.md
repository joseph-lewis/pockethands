---
tags: [project-doc, openhandapp, 9router, claude-effort, diagnostics, observability]
date: 2026-06-23
status: complete
---
# 9Router Claude Effort — Dedicated Per-Request Decision Log (B4)

## Summary

Added a **dedicated diagnostic log** (`claude-effort.log`) to the self-hosted
9Router Claude-effort patch so every `cc/claude-*-<effort>` request records ONE
JSON line describing exactly what the thinking-injection logic decided (and why)
— out of the noisy main `nssm-out.log`. This was driven by a live report that
`cc/claude-opus-4-8-xhigh` "feels dumber and slower than base, says it's done but
the files aren't created." The log makes that class of report triageable from a
clean, parseable file instead of grepping the firehose.

## What Changed

- `pockethands/9router-patches/apply-claude-effort.js`
  - Bumped `SENTINEL_B` **B3 → B4** (forces the patcher to re-apply over a
    B3-patched chunk; the sentinel is what makes a re-run a no-op).
  - Added a `__celog(decision, extra)` helper **inside** the injected minified-JS
    string that 9Router's request-dispatch chunk (`6379.js`) runs. It appends one
    JSON line per effort request to `%APPDATA%\9router\claude-effort.log`.
  - Wired `__celog(...)` into every decision branch of the thinking logic:
    `skipped_mid_tool_loop`, `inbound_thinking_preserved`, `thinking_enabled`
    (with `budget` + `raised`), and `no_thinking` (effort=none / budget 0).
- `pockethands/9router-patches/read-effort-log.sh` (new) — Mac-side reader that
  SSHes to the Windows host and pretty-prints / filters the log.
- `C:\9router-patches\effortlog.ps1` (server, not in repo) — the PowerShell
  pretty-printer the Mac script invokes.
- `pockethands/9router-patches/test/patch.test.js` — existing Test 4b runtime
  guards still pass (132/132); they runtime-eval the injected snippet, so they
  also prove the new logger code is syntactically valid and non-throwing.

## Each log line (JSON) captures

```json
{"t":"2026-06-23T02:36:34.748Z","effort":"xhigh","model":"claude-opus-4-8",
 "decision":"thinking_enabled","nmsgs":1,"last3":["user:string"],
 "stream":true,"maxTokens":40960,"ultracode":false,"budget":32768,"raised":true}
```

- `decision` — one of `thinking_enabled` | `skipped_mid_tool_loop` |
  `no_thinking` | `inbound_thinking_preserved`.
- `last3` — the last 3 message shapes: `role[+tc][+tcid]:contentType`. This is
  the field that reveals WHY the mid-tool-loop guard did/didn't fire.
- `budget` / `raised` — the thinking budget applied + whether `max_tokens` was
  bumped to keep `budget < max_tokens` (Anthropic R1 rule).

## Root-cause finding (the "xhigh feels dumber" investigation)

Live `nssm-out.log` analysis of the user's real session showed:

1. **The tool-loop guard works.** A synthetic mid-loop request (last message
   `role:"tool"`) is correctly logged `skipped_mid_tool_loop` — thinking is NOT
   injected mid-loop, so we don't violate Anthropic's thinking-block-continuity
   rule.
2. **Most heavy tool-loop traffic arrives as the BASE model.** In the user's
   actual session, the `cc/claude-opus-4-8-xhigh` suffix only appeared on a few
   turns; the bulk of the tool-loop continuations came in as plain
   `cc/claude-opus-4-8`. So the heavy "real work" phase largely ran as base —
   which is why xhigh "felt like base but slower/flakier" rather than smarter.
3. Pre-fix, some genuine xhigh tool-loop turns burned the full 32k thinking
   budget (8,875 tokens / 104 s) then emitted a tiny action — the degradation
   pattern. The B3 guard already addresses this; B4 adds the **observability**
   to confirm it on real traffic next time it's reported.

## Deployment / self-heal

The NSSM service runs as **LocalSystem**, so the dedicated log lands at:

```
C:\Windows\system32\config\systemprofile\AppData\Roaming\9router\claude-effort.log
```

(The `read-effort-log.sh` reader checks both that path and the Administrator
profile.) The B4 patch re-applies automatically on every service start via
`launcher.cmd` (which runs `apply-claude-effort.js`), and self-heals after an
`npm i -g 9router` upgrade because it anchors on stable minified substrings.

## How to read the log

```bash
# from pockethands/9router-patches/ on the Mac:
./read-effort-log.sh             # last 40 decisions, pretty-printed
./read-effort-log.sh 80 xhigh    # last 80, only effort=xhigh
./read-effort-log.sh 40 "" skipped_mid_tool_loop  # only the skip decisions
./read-effort-log.sh raw         # raw JSONL tail (pipe into jq)
```

## Sentinel review

`pass_with_warnings` (auto/quick mode). Two **medium** findings were valid and
fixed before final deploy:
- **Directory not created before append** → added `fs.mkdirSync(dir,{recursive})`
  (LocalSystem's `%APPDATA%\9router` may not pre-exist). Verified by writing into
  a fresh, non-existent dir.
- **Synchronous `appendFileSync` on the request hot path** → switched to async
  `fs.appendFile(...,cb)` (fire-and-forget) so the per-request log never blocks
  the Node event loop.

Two **low** warnings were acknowledged but not actioned: (a) the logger is a
long string-splice — inherent to patching a minified chunk, unavoidable here;
(b) no correlation/request id — not available at this injection point in 9Router.

## Key Files

- `pockethands/9router-patches/apply-claude-effort.js` — the B4 logger (in
  `CC_THINKING_REPLACEMENT`) + `SENTINEL_B` bump.
- `pockethands/9router-patches/read-effort-log.sh` — Mac-side reader.
- `pockethands/9router-patches/test/patch.test.js` — 132/132 pass (Test 4b
  runtime-evals the injected snippet).
- `C:\9router-patches\effortlog.ps1` (server) — PowerShell pretty-printer.

## Dependencies / Side Effects

- The log writes to the LocalSystem profile data dir; nothing else reads/writes
  it. It is append-only and unbounded — if it ever grows large, truncate it
  manually (no rotation is wired yet).
- If `apply-claude-effort.js` is edited again, keep the injected JS string
  **brace-balanced** — the Test 4b harness `new Function`-evals it, so an
  imbalance fails the suite (this is the guard rail that caught a prior bug).
