---
tags: [project-doc, openhandapp, 9router, claude, effort, infrastructure, prd]
date: 2026-06-22
status: planned
---

# 9Router — Claude Effort-Level Model Variants (update-surviving patch overlay)

## Goal (one paragraph)

Add per-effort-level **Claude** model variants to our self-hosted **9Router**
instance (the OpenAI-compatible API behind `ai.jeltechsolutions.com`), so that in
addition to the existing flat `cc/claude-opus-4-8`, `cc/claude-sonnet-4-6`,
`cc/claude-haiku-4-5-20251001` models, we also expose effort-suffixed variants
(e.g. `cc/claude-opus-4-8-xhigh`, `-max`, and ideally `-ultracode`) that map to a
higher/lower Anthropic extended-thinking budget. The base (un-suffixed) model must
keep working **exactly as it does today**. This must apply **only to the `cc`
(Claude Code) provider** for now — opus, sonnet, haiku families (and later
fable/mythos when they return). The whole change must be delivered as an
**idempotent patch overlay that survives `npm i -g 9router` updates and process
restarts**, with a backup so we can revert, and **without disturbing logged-in
accounts / OAuth tokens / usage DB** (those live in the data dir, not the package).

## CRITICAL CONTEXT — read this before touching anything

**This is the CORRECT target (verified):**
- `ai.jeltechsolutions.com` → Caddy reverse_proxy → `localhost:20128` → **9Router**
  (npm global package, OpenAI-compatible API). The Caddyfile line literally reads:
  `# Reverse-proxy ai.jeltechsolutions.com -> local 9Router (OpenAI-compatible API on :20128)`.
- **NOT** `ai2.jeltechsolutions.com` (→ `localhost:20130`). That is the user's
  separate Claude-PTY bridge (`C:\9router2-home`), a **failed/abandoned** project.
  DO NOT touch it. The user already built effort levels there and it never worked.
  Ignore everything under `C:\9router2-home`.

**Server access (Windows host, NOT WSL):**
- SSH: `sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh -o StrictHostKeyChecking=no MVRAdmin@100.74.102.102 '<cmd>'`
  - The password file is the same `wsl_password` (9 bytes) on the Mac.
  - This logs into **Windows** (`ws2022a\mvradmin`, host `WS2022`), a cmd shell by
    default. `;` does NOT chain in cmd — use `&` or separate SSH calls, or invoke
    `powershell -NoProfile -Command "..."`. PowerShell quoting over SSH is painful;
    prefer pulling files down with `type "<winpath>"` redirected to a local file,
    editing locally, and pushing back.
  - Strip the SSH post-quantum warning lines by piping through
    `grep -vE "WARNING:|post-quantum|store now|upgraded|openssh.com/pq"`.

**9Router install layout (verified 2026-06-22, version 0.5.2):**
- Package root: `C:\Users\Administrator\AppData\Roaming\npm\node_modules\9router\`
- Entry: `node app/custom-server.js` (runs as PID-of-the-day on port 20128;
  launched with `--max-old-space-size=6144`).
- The real logic is a **minified Next.js production bundle**:
  - MITM proxy core: `app/src/mitm/server.js` (319 KB, minified; contains the
    proxy plumbing but NOT the model catalog).
  - **Model catalog + provider definitions + request transforms live in the
    Next.js server chunks:** `app/.next-cli-build/server/chunks/*.js` (minified).
- **Data dir (survives updates, holds logins/tokens/usage):**
  `C:\Users\Administrator\AppData\Roaming\9router\` (subdirs: `bin/ db/ logs/ runtime/`,
  plus `mitm/aliases.json` runtime cache, plus `update/status.json` from the updater).
  **Never delete or rewrite this dir.** This is WHY logins already survive updates.

**Update mechanism (the thing we must survive) — from `app/src/lib/updater/updater.js`:**
- Update = a detached process runs `npm i -g 9router --prefer-online`, which
  **completely replaces** `node_modules\9router\` (wiping any direct chunk edits).
- After install it relaunches the app via `UPDATER_RELAUNCH_CMD` /
  `UPDATER_RELAUNCH_ARGS` env (only if `UPDATER_RELAUNCH=1`), then opens the
  dashboard. Updater listens on port 20129 for status; app port is 20128.
- The launcher is a Windows Scheduled Task / cmd launcher (there is a
  `9router2-launcher.cmd` + `9router2-task.xml` for the *other* instance; the real
  9Router launcher for :20128 must be located — likely a scheduled task or a
  `9router`/`9r` CLI `start` command from `cli.js`). FINDING THE REAL LAUNCH PATH
  FOR :20128 IS PART OF THIS TASK.

## How 9Router ALREADY does effort levels (the proven pattern to copy)

9Router **already implements effort-suffixed model variants for the `cx`
(Codex / OpenAI) provider**. We are replicating that exact mechanism for `cc`
(Claude). There are THREE moving parts, all in the minified chunks:

### Part A — the model CATALOG (what `/v1/models` lists + the UI dropdown)

In `app/.next-cli-build/server/chunks/7234.js` (and an apparent duplicate in
`9022.js` — determine which is actually loaded at runtime, or patch both), the
`cc` provider object looks like:

```js
// provider header (abbreviated) — note the anthropic-beta header already
// includes "effort-2025-11-24" which is the Anthropic effort beta:
{ ...,
  headers:{ "anthropic-beta":"...,effort-2025-11-24,structured-outputs-2025-12-15,fast-mode-2026-02-01,...",
            "User-Agent":"claude-cli/2.1.92 (external, sdk-cli)", ... },
  quirks:{ cloakToolsOnOAuth:true },
  auth:{ apiKey:{header:"x-api-key",scheme:"raw"},
         oauth:{header:"Authorization",scheme:"bearer"},
         hooks:["claudeOverlay"] },
  usage:{ ... },
  models:[
    {id:"claude-opus-4-8",name:"Claude Opus 4.8"},
    {id:"claude-opus-4-7",name:"Claude Opus 4.7"},
    {id:"claude-opus-4-6",name:"Claude Opus 4.6"},
    {id:"claude-sonnet-4-6",name:"Claude Sonnet 4.6"},
    {id:"claude-opus-4-5-20251101",name:"Claude 4.5 Opus"},
    {id:"claude-sonnet-4-5-20250929",name:"Claude 4.5 Sonnet"},
    {id:"claude-haiku-4-5-20251001",name:"Claude 4.5 Haiku"}
  ],
  oauth:{ clientId:"9d1c250a-...", ... }, ... }
```

The Codex provider's catalog (in `1892.js`/`8613.js`, with pricing too) lists the
suffixed variants as separate model entries, e.g.:
`gpt-5.3-codex`, `gpt-5.3-codex-xhigh`, `gpt-5.3-codex-high`, `gpt-5.3-codex-low`,
`gpt-5.3-codex-none`, `gpt-5.3-codex-spark`. **Each effort level is its own
catalog entry.** So for Claude we ADD entries like `claude-opus-4-8-xhigh`,
`claude-opus-4-8-max`, etc., alongside the base entries.

### Part B — the request TRANSFORM (suffix → effort/thinking)

In `app/.next-cli-build/server/chunks/8202.js`, the Codex `transformRequest`
strips the suffix and converts it to `reasoning`:

```js
// codex transform (verbatim, minified, in 8202.js):
let g=null;
for(let a of["none","low","medium","high","xhigh"])
  if(b.model.endsWith(`-${a}`)){ g=a; b.model=b.model.replace(`-${a}`,""); break }
if(b.reasoning) b.reasoning.summary||(b.reasoning.summary="auto");
else { let a=b.reasoning_effort||g||"low"; b.reasoning={effort:a,summary:"auto"} }
delete b.reasoning_effort; ...
```

i.e. **the suffix is stripped off the model name, then re-expressed as an effort
field; the upstream only ever sees the base model name + an effort/thinking param.**

### Part C — the universal effort→thinking NORMALIZER (already exists!)

`app/.next-cli-build/server/chunks/5607.js` contains a provider-aware
thinking/effort normalization layer. It already knows how to turn an effort level
into a Claude-style thinking block. Relevant verbatim fragments:

```js
// adaptive thinking → enabled w/ budget:
a.thinking?.type==="adaptive" && k.test(b) && (a.thinking={type:"enabled",budget_tokens:1e4})
// effort/range → budget_tokens:
let a=q(g,d.thinkingRange); b.thinking = -1===a ? {type:"enabled"} : {type:"enabled",budget_tokens:a||8192};
// effort string normalisation (note: "xhigh"/"max" handled here):
a && (b.reasoning_effort = "xhigh"===a||"max"===a ? "high" : a)
// provider-level thinking override (on/off):
a={...a,thinking:{type:"enabled",budget_tokens:1e4}}   // "on"
a={...a,thinking:{type:"disabled"}}                     // "off"
```

So the **infrastructure to map effort → Anthropic `thinking:{type:"enabled",
budget_tokens:N}` already exists**. There is a per-provider `thinkingRange`
config and a `q(effort, range)` function that yields a budget. The cleanest
implementation is: add a Claude `transformRequest`-equivalent (or extend
`claudeOverlay` / the cc transform) that strips the effort suffix and feeds the
existing normalizer — mirroring Part B for `cc`.

NOTE: `claudeOverlay` (defined in `8202.js`) is currently ONLY a header-overlay
hook (it merges `anthropic-beta` and other headers). It does NOT currently parse
effort. The effort-suffix stripping for `cc` must be added at the cc request
transform layer, BEFORE the body is sent upstream, and must set
`thinking`/`reasoning_effort` such that the existing normalizer (5607.js) produces
the right `budget_tokens` for Claude.

## RESOLVED FINDINGS (researched 2026-06-22 from the live bundle — use, don't re-derive)

### F1 — Default effort for `cc/claude-opus-4-8` (and sonnet/haiku) = NONE (pass-through)

**DEFINITIVELY ANSWERED.** The `cc` provider catalog entry (chunk 7234.js/9022.js)
carries NO default `effort`, NO default `thinking`, NO `providerThinking` override.
The effort resolver (chunk 5607.js) reads, in order: model-name suffix →
`reasoning_effort` → `thinking{}` → `output_config.effort`. If NONE are present it
returns `override:null` → **9Router injects nothing and passes the request upstream
bare.** So today opus-4.8 / sonnet-4.6 / haiku run with **no forced extended
thinking** — it's whatever the client sends, default none. ⇒ The base (un-suffixed)
models are already pass-through, so "base behaves identically after patch" is
satisfied as long as we ONLY add new suffixed catalog entries and don't alter the
resolver's null path.

### F2 — 9Router ALREADY has the full effort engine; only the CATALOG lacks cc variants

The named-level → thinking-budget map already exists (chunk 5607.js, verbatim):

```js
{ none:0, minimal:512, low:1024, medium:8192, high:24576, xhigh:32768, max:128000 }
```

Two Claude thinking "formats" are already implemented in the same chunk:
- `claude-adaptive` → emits `output_config:{ effort:<level> }`  (note: `xhigh`→`high`)
- `claude-budget`   → emits `thinking:{ type:"enabled", budget_tokens:<mapped> }`

And the model-string parser already handles suffixes generically:
`-none/-off`→none, `-auto`→auto, `-<digits>`→explicit budget, `-<name>` (where name
∈ the level map) → that level; unknown suffix → no override. So the engine to turn
`claude-opus-4-8-xhigh` into a 32768-token thinking budget **already exists**.

⇒ **The patch is SMALLER than first assumed.** The reason only flat `cc/...` models
show up is that the `cc` provider's `models:[...]` array simply doesn't LIST the
variant ids, AND we must confirm the cc provider's resolved `thinkingFormat` is
`claude-budget` (or `claude-adaptive`) so the suffix actually maps. Primary work:
(a) add suffixed catalog entries for cc opus/sonnet/haiku; (b) verify/ensure cc
routes to the claude-budget format so the existing engine fires; (c) the
suffix-strip already happens in the resolver — confirm it strips for `cc` too
(it's provider-generic) rather than re-implementing the codex-style strip.

### Remaining open questions (still research, don't guess)

1. (was Q1 — RESOLVED, see F1.) Just CONFIRM with one live `/v1/chat/completions`
   capture of un-suffixed `cc/claude-opus-4-8` that the upstream body has no
   `thinking`/`output_config` — i.e. matches the pass-through finding.

2. **Which chunk is actually loaded at runtime — `7234.js` or `9022.js`?** Both
   contain a `cc` catalog + `claudeOverlay`. One may be the client bundle and one
   the server bundle, or one may be dead code. Patch the LIVE one (verify via
   `/v1/models` reflecting the change after restart). Safest: patch whichever the
   running server actually requires; if ambiguous, patch both identically.

3. **Does Anthropic's API allow `thinking` + streaming + tool-calls together for
   these models via 9Router's upstream (Claude Code OAuth)?** The cc provider uses
   the Claude Code CLI OAuth path (`cloakToolsOnOAuth`). Verify a suffixed variant
   returns a real streamed response WITH thinking AND still tool-calls. This is the
   single most important correctness test.

4. **`-ultracode` / "workflows":** Determine whether the Anthropic effort beta
   (`effort-2025-11-24`) actually supports an "ultracode" / workflow-launching
   level, or whether that's a Codex-only / Cursor-only concept. If Anthropic has no
   such level, DO NOT fabricate one — document it and expose only the levels
   Anthropic genuinely supports (likely: none/low/medium/high, possibly an
   `xhigh`→high alias). If it DOES exist, wire it. Either way, report the finding.

5. **Effort level set for Claude:** decide the suffix set. Proposed (subject to
   Q4): `-none`, `-low`, `-medium`, `-high`, `-xhigh` (xhigh may alias to high if
   Anthropic caps there), plus optionally `-max` (max budget) and `-ultracode`
   (only if real). Apply to: opus-4-8, opus-4-7, sonnet-4-6, haiku-4-5-20251001
   (and keep it data-driven so fable/mythos can be added later in one line).

## Required deliverable — the patch-overlay system (survives updates + restarts)

Direct chunk edits get wiped by `npm i -g`. So build an **idempotent re-applicable
patch system**, authored on the Mac in THIS repo (source of truth) and deployed to
the Windows host:

1. **Repo-side patch source** (committed here, e.g. under
   `pockethands/9router-patches/`):
   - A documented, idempotent patch script (Node.js preferred, since Node is on the
     box) `apply-claude-effort.js` that:
     a. Locates the installed package
        (`%APPDATA%\npm\node_modules\9router`).
     b. Reads `package.json` version + records it (so we know which version the
        patch was validated against; warn loudly if a NEW unvalidated version is
        detected, but still attempt — fail safe, never brick).
     c. Takes a **timestamped backup** of every chunk it touches to
        `%APPDATA%\9router\patch-backups\<version>-<ts>\` BEFORE editing.
     d. Applies the catalog additions (Part A) + the suffix→effort transform
        (Part B) via **anchored string replacement** (match on stable, unique
        minified substrings; abort with a clear message if an anchor isn't found
        rather than corrupting the bundle).
     e. Is **idempotent**: running twice is a no-op (detect an already-applied
        marker, e.g. a sentinel comment or the presence of the new model ids).
     f. Verifies post-patch by requiring the new model ids to be present.
2. **Auto-reapply after update:** hook the patch so it re-runs automatically after
   every `npm i -g 9router`. Options (pick the most robust for Windows):
   - Wrap/replace the launcher (scheduled task / cmd) so it runs
     `node apply-claude-effort.js` BEFORE `node app/custom-server.js` on every
     start. Since the updater relaunches the app, a start-time patch hook covers
     both "after update" and "after restart/reboot".
   - This is the preferred approach: **patch-on-start** is simplest and covers all
     cases (update, manual restart, reboot). Keep a copy of the patch script
     OUTSIDE the package (e.g. in the data dir or a fixed `C:\9router-patches\`)
     so it itself survives updates.
3. **Manual update runbook:** document the exact steps the user runs for a manual
   update: trigger update (or `npm i -g 9router@latest`), confirm patch auto-reran,
   verify `/v1/models` shows the variants, smoke-test one suffixed model. Include
   the revert procedure (restore from `patch-backups`, or just re-run `npm i -g` to
   get clean upstream).
4. **Backup BEFORE first deploy:** snapshot the entire current
   `node_modules\9router` (or at least the touched chunks) to a safe location on
   the box so we can revert this very first change.

## Acceptance criteria (all must pass, tested LIVE against :20128)

- [ ] `GET https://ai.jeltechsolutions.com/v1/models` lists the new Claude variants
      (e.g. `cc/claude-opus-4-8-xhigh`) alongside the unchanged base models.
- [ ] Base `cc/claude-opus-4-8` behaves IDENTICALLY to pre-patch (same default
      effort/thinking — confirmed by request capture, not assumption).
- [ ] A suffixed variant (e.g. `cc/claude-opus-4-8-xhigh`) returns a correct
      streamed completion, with extended thinking actually engaged, AND tool-calls
      still work.
- [ ] Effort variants exist for opus + sonnet + haiku families.
- [ ] Re-running the patch script is a clean no-op (idempotent).
- [ ] Simulated update (`npm i -g 9router` then restart) → variants come back
      automatically via the start-time patch hook. Logins/usage DB untouched.
- [ ] Timestamped backup exists and a documented revert restores stock behavior.
- [ ] No other provider (cx/kr/kc/cl/gh) is affected.
- [ ] Patch source + runbook committed to this repo.

## Test plan

1. **Static:** unit-test the `apply-claude-effort.js` anchor matching against a
   saved copy of the real chunks (committed as a fixture) — assert anchors found,
   assert idempotency, assert new ids injected, assert backup written.
2. **Live models list:** curl `/v1/models`, assert variants present, assert base
   models still present, assert no dupes.
3. **Live base-model regression:** send a normal request to `cc/claude-opus-4-8`,
   capture the upstream body, diff against a pre-patch capture — must be identical.
4. **Live variant:** send to `cc/claude-opus-4-8-xhigh` with streaming + a tool
   definition; assert (a) 200 streamed, (b) thinking/`budget_tokens` present in the
   upstream body at the expected higher value, (c) a tool_call round-trips.
5. **Update-survival:** re-run `npm i -g 9router` on the box (it'll reinstall the
   same 0.5.2 — fine), confirm the start hook re-applied the patch and variants
   are back after relaunch, and that `%APPDATA%\9router` (accounts/tokens) is
   untouched (logins still valid — no re-login needed).
6. **Revert:** restore from backup, confirm stock `/v1/models`, then re-apply.

## Guardrails / DO-NOT

- DO NOT touch `ai2` / `C:\9router2-home` (the failed PTY bridge).
- DO NOT modify or delete the data dir `%APPDATA%\9router` (logins/tokens/usage).
- DO NOT enable any auto-update; updates stay MANUAL (user-triggered).
- DO NOT brick the bundle: if an anchor is missing (upstream changed the minified
  output), ABORT the patch with a clear message and leave the stock bundle intact —
  the server must still start un-patched rather than fail.
- DO NOT hardcode a fake "ultracode" thinking level unless Anthropic genuinely
  supports it — verify first (Q4).
- Keep all changes Claude-only (`cc` provider) for now.
- Commit overlay/patch source to git BEFORE any restart/redeploy (repo is source
  of truth; the box is a deploy target).

## Brief solution rundown (fill in at completion)

<to be completed by the loop: what was patched, where, how it survives updates,
the final effort suffix set, the default-effort finding for the base models, and
the verified live test results.>

