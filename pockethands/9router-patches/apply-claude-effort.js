#!/usr/bin/env node
/*
 * apply-claude-effort.js — idempotent patch overlay for 9Router (cc / Claude provider).
 *
 * Adds per-effort-level Claude model variants (e.g. claude-opus-4-8-xhigh) to the
 * self-hosted 9Router install, mirroring the EXISTING Codex (cx) effort-suffix
 * mechanism. Two moving parts are patched, both in the minified Next.js chunks:
 *
 *   Part A — CATALOG: inject suffixed model entries next to the base cc models in
 *            the chunk(s) that hold the cc provider catalog (7234.js / 9022.js).
 *            ALSO applied to the CLIENT (browser) bundle under static/chunks/ —
 *            the dashboard "Available Models" cards render from a SEPARATE baked
 *            copy of the catalog (webpack module 12090 / PROVIDER_MODELS), so the
 *            same anchored catalog patch must land there too or the variants list
 *            via the API but never SHOW as cards. Client filenames are
 *            content-hashed (505-<hash>.js) so we glob for the anchor.
 *   Part B — TRANSFORM: in the GENERIC provider executor's per-attempt loop
 *            (`class i.execute()`, chunk 5607.js), strip the effort suffix off the
 *            model arg ONCE — at the earliest common point before buildUrl/body/
 *            transformRequest consume it — and re-express it as reasoning_effort so
 *            the existing effort->thinking normalizer engages extended thinking.
 *            cc-gated (this.provider==="claude" + "claude-" model + known suffix) so
 *            no other provider is affected. (Re-anchored from 8202.js after the
 *            8202 transformRequest path was empirically falsified by a live 404.)
 *
 * Design rules (see docs/9ROUTER_CLAUDE_EFFORT_VARIANTS_PRD_2026-06-22.md):
 *   - ANCHORED string replacement on stable, unique minified substrings.
 *   - ABORT (never corrupt) if an anchor is missing — the stock bundle must still
 *     start un-patched rather than break.
 *   - IDEMPOTENT: a sentinel marker makes a second run a no-op.
 *   - TIMESTAMPED BACKUP of every touched chunk before editing, into the DATA dir
 *     (%APPDATA%\9router\patch-backups\<version>-<ts>\) which survives updates.
 *   - NEVER touch the data dir contents (logins/tokens/usage) — only read its path.
 *   - cc (Claude) ONLY. No other provider is affected.
 *
 * Usage:
 *   node apply-claude-effort.js               # apply (idempotent)
 *   node apply-claude-effort.js --dir <pkg>   # override package root (for tests)
 *   node apply-claude-effort.js --verify      # report patched/unpatched, exit 0/1
 *   node apply-claude-effort.js --dry-run     # show what WOULD change, no writes
 *   node apply-claude-effort.js --backup-dir <dir>  # override backup destination
 */

'use strict';

const fs = require('fs');
const path = require('path');
const os = require('os');

// ---------------------------------------------------------------------------
// Configuration
// ---------------------------------------------------------------------------

// The version this patch's anchors were authored/validated against. A different
// installed version triggers a loud warning but the patch still ATTEMPTS to apply
// (anchored matching is the real safety net — a missing anchor aborts cleanly).
const VALIDATED_VERSION = '0.5.2';

// Sentinels that mark a chunk as already-patched (idempotency). These MUST be
// COMPLETE block comments — the suffix (A/B) lives INSIDE the comment, never as a
// bare trailing identifier in the code stream. A previous version emitted
// `/*__CLAUDE_EFFORT_PATCH__*/` + 'A', which left a bare `A`/`B` token after the
// comment: in the catalog array that is a syntax error (`},A{...}`), and in the
// transform body it is a runtime `ReferenceError: A is not defined`. Either one
// crashes the cc provider chunk → 500 on /v1/models. Keep these self-contained.
const SENTINEL_A = '/*__CLAUDE_EFFORT_PATCH_A__*/';
// B3 (2026-06-23): the thinking-injection splice was revised to (R1) keep
// budget_tokens < max_tokens and (R2) skip thinking inside a tool-use loop, after
// a live "-xhigh collapses on tool use" report. Bumped B2→B3 so the patcher
// RE-APPLIES over an already-B2-patched chunk (the sentinel is what makes a run a
// no-op; an unchanged sentinel would leave the old, broken splice in place).
// B4 (2026-06-23): added a DEDICATED per-effort-request decision log written to a
// SEPARATE file (`%APPDATA%\9router\claude-effort.log`) so the
// thinking-enabled/skipped decision + full message shape (effort, model, nmsgs,
// last-3 roles & content types, budget, max_tokens, raised) is durably captured
// OUT of the noisy main nssm-out.log and survives restarts/log-rotation. Drove the
// "-xhigh feels dumber, claims done but no files" investigation: we needed to see
// the EXACT inbound message shape on real client traffic without it getting buried.
// Bumped B3→B4 to force re-application over the B3 chunk.
const SENTINEL_B = '/*__CLAUDE_EFFORT_PATCH_B4__*/';

// The effort suffix set we expose for Claude. Each suffix is stripped off the model
// id at the dispatch layer (Part B, 6379.js) and mapped to an Anthropic-native
// thinking budget (none=>no thinking, …, max=>128k budget_tokens) on the request
// body. Exposed as distinct catalog entries so callers can pick them per request.
// `ultracode` is handled SEPARATELY (opus-4.8-only, via buildVariantEntries + the
// Part B strip) — it is NOT a real Anthropic effort level but a Claude-Code client
// alias for xhigh + a workflow-permission system message (fan-out unproven through
// the API — see ULTRACODE_DYNAMIC_WORKFLOWS_BEHAVIOR.md).
const EFFORT_SUFFIXES = ['none', 'low', 'medium', 'high', 'xhigh', 'max'];

// The base cc model ids that get effort variants. Data-driven: add fable/mythos here
// later in one line each. These ids MUST match the cc catalog in the chunk.
const CC_BASE_MODELS = [
  { id: 'claude-opus-4-8', name: 'Claude Opus 4.8' },
  { id: 'claude-opus-4-7', name: 'Claude Opus 4.7' },
  { id: 'claude-sonnet-4-6', name: 'Claude Sonnet 4.6' },
  { id: 'claude-haiku-4-5-20251001', name: 'Claude 4.5 Haiku' },
];

// Self-describing display label per effort suffix, shown verbatim on the dashboard
// "Available Models" cards / `/v1/models` `name`. Shape: "<eff> (<hint>)" so each
// card is unambiguous about how much thinking it buys. (PRD §F5.)
const EFFORT_LABEL = {
  none: 'none (no extended thinking)',
  low: 'low (light reasoning)',
  medium: 'medium (balanced)',
  high: 'high (deep reasoning)',
  xhigh: 'xhigh (long-horizon)',
  max: 'max (no token cap)',
};

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

function log(msg) {
  process.stdout.write(`[claude-effort-patch] ${msg}\n`);
}

function warn(msg) {
  process.stderr.write(`[claude-effort-patch][WARN] ${msg}\n`);
}

function die(msg, code = 1) {
  process.stderr.write(`[claude-effort-patch][ABORT] ${msg}\n`);
  process.exit(code);
}

function parseArgs(argv) {
  const out = { dir: null, backupDir: null, verify: false, dryRun: false };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--dir') out.dir = argv[++i];
    else if (a === '--backup-dir') out.backupDir = argv[++i];
    else if (a === '--verify') out.verify = true;
    else if (a === '--dry-run') out.dry_run = (out.dryRun = true);
    else die(`unknown arg: ${a}`);
  }
  return out;
}

// Default install root on the Windows host. Overridable via --dir (tests use a
// temp copy of the fixtures). On non-Windows, %APPDATA% is absent; --dir is required.
function defaultPackageRoot() {
  const appData = process.env.APPDATA;
  if (appData) {
    return path.join(appData, 'npm', 'node_modules', '9router');
  }
  return null;
}

// The data dir survives updates and is where we drop backups. NEVER write to its
// existing subdirs (bin/db/logs/runtime) — only our own patch-backups/ subdir.
function defaultDataDir() {
  const appData = process.env.APPDATA;
  if (appData) return path.join(appData, '9router');
  return null;
}

function readPackageVersion(pkgRoot) {
  try {
    const p = path.join(pkgRoot, 'package.json');
    const j = JSON.parse(fs.readFileSync(p, 'utf8'));
    return j.version || 'unknown';
  } catch (e) {
    return 'unknown';
  }
}

function chunksDir(pkgRoot) {
  return path.join(pkgRoot, 'app', '.next-cli-build', 'server', 'chunks');
}

// The CLIENT (browser) bundle dir. The dashboard "Available Models" card renders
// from a SEPARATE copy of the cc catalog baked into the client JS (webpack module
// 12090 / `PROVIDER_MODELS`), NOT from the server chunks. So the catalog patch
// (Part A) must ALSO be applied here or the variants list correctly via the API
// (/v1/models, /api/models) but never SHOW as cards in the dashboard UI.
// Client chunk filenames are content-hashed (e.g. 505-189215c1255c77e3.js) and
// change every build, so we GLOB this dir for the anchor rather than hardcoding.
function clientChunksDir(pkgRoot) {
  return path.join(pkgRoot, 'app', '.next-cli-build', 'static', 'chunks');
}

// Recursively collect *.js files under a dir (the static chunks tree is nested:
// chunks/, chunks/app/(dashboard)/..., etc.). Returns absolute paths. Best-effort:
// a missing dir yields []. We cap traversal to .js files to keep it cheap.
function collectJsFiles(dir) {
  const out = [];
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch (e) {
    // A genuinely-missing static/chunks dir is normal on some builds (no warn),
    // but any OTHER errno (EACCES/EPERM/EIO …) is a real problem the operator
    // needs to see — it would otherwise silently collapse the client-UI patch
    // into a no-op. Surface the path + code so prod diagnosis isn't blind.
    if (e && e.code !== 'ENOENT') {
      warn(`could not read client chunks dir ${dir}: ${e.code || e.message}`);
    }
    return out;
  }
  for (const ent of entries) {
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) {
      out.push(...collectJsFiles(full));
    } else if (ent.isFile() && ent.name.endsWith('.js')) {
      out.push(full);
    }
  }
  return out;
}

// Find client chunk(s) that carry the cc catalog anchor (the base cc models array).
// Returns absolute file paths. Reads each candidate once; only those containing the
// anchor (or already carrying SENTINEL_A) are returned — that keeps the patched set
// minimal and avoids touching unrelated bundles.
function findClientCatalogChunks(pkgRoot) {
  const dir = clientChunksDir(pkgRoot);
  const files = collectJsFiles(dir);
  const hits = [];
  for (const f of files) {
    let content;
    try {
      content = fs.readFileSync(f, 'utf8');
    } catch (e) {
      // Don't let one unreadable chunk hide the anchor from the rest, but DO
      // surface the failing path+code — a permission error on the very chunk
      // that carries the anchor would otherwise look like "anchor not found".
      warn(`could not read client chunk ${f}: ${e.code || e.message}`);
      continue;
    }
    if (content.includes(CC_CATALOG_ANCHOR) || content.includes(SENTINEL_A)) {
      hits.push(f);
    }
  }
  return hits;
}

// ---------------------------------------------------------------------------
// Part A — CATALOG patch
// ---------------------------------------------------------------------------
//
// The cc catalog appears as a UNIQUE, stable minified array:
//   models:[{id:"claude-opus-4-8",name:"Claude Opus 4.8"},{id:"claude-opus-4-7",
//   name:"Claude Opus 4.7"},{id:"claude-opus-4-6",name:"Claude Opus 4.6"},{id:
//   "claude-sonnet-4-6",name:"Claude Sonnet 4.6"},{id:"claude-opus-4-5-20251101",
//   name:"Claude 4.5 Opus"},{id:"claude-sonnet-4-5-20250929",name:"Claude 4.5
//   Sonnet"},{id:"claude-haiku-4-5-20251001",name:"Claude 4.5 Haiku"}]
//
// We anchor on the EXACT base array string (uniquely identifies the cc catalog),
// and replace it with the same array + the injected variant entries, wrapped with a
// sentinel so re-runs are no-ops. Variants are inserted right before the closing `]`.

const CC_CATALOG_ANCHOR =
  'models:[{id:"claude-opus-4-8",name:"Claude Opus 4.8"},' +
  '{id:"claude-opus-4-7",name:"Claude Opus 4.7"},' +
  '{id:"claude-opus-4-6",name:"Claude Opus 4.6"},' +
  '{id:"claude-sonnet-4-6",name:"Claude Sonnet 4.6"},' +
  '{id:"claude-opus-4-5-20251101",name:"Claude 4.5 Opus"},' +
  '{id:"claude-sonnet-4-5-20250929",name:"Claude 4.5 Sonnet"},' +
  '{id:"claude-haiku-4-5-20251001",name:"Claude 4.5 Haiku"}]';

// Opus-4.8-only special variant: `ultracode`. NOT an Anthropic API effort level —
// it is a Claude Code CLI *client* setting that internally sends xhigh effort PLUS
// a system-prompt nudge granting the model permission to auto-orchestrate Dynamic
// Workflows. Through 9Router's API path we approximate it as: strip suffix ->
// upstream claude-opus-4-8, set xhigh-budget thinking, AND inject a workflow
// system message (see Part B). Real CLI-style workflow fan-out is unproven through
// the API; this gives the deep-thinking + workflow-permission behavior. Exposed on
// opus-4.8 only (per product decision 2026-06-22).
const ULTRACODE_BASE_ID = 'claude-opus-4-8';

function buildVariantEntries() {
  const entries = [];
  for (const base of CC_BASE_MODELS) {
    for (const eff of EFFORT_SUFFIXES) {
      const id = `${base.id}-${eff}`;
      // Shape: "<Base> — <eff> (<hint>)" so the dashboard card is self-describing.
      const name = `${base.name} \u2014 ${EFFORT_LABEL[eff] || eff}`;
      entries.push(`{id:${JSON.stringify(id)},name:${JSON.stringify(name)}}`);
    }
  }
  // ultracode — opus-4.8 only. Flagged experimental (workflow fan-out unproven
  // through 9Router's API path — see Part B + ULTRACODE doc).
  entries.push(
    `{id:${JSON.stringify(ULTRACODE_BASE_ID + '-ultracode')},` +
      `name:${JSON.stringify('Claude Opus 4.8 \u2014 ultracode (xhigh + auto workflows \u26a0 experimental)')}}`
  );
  return entries.join(',');
}

// Returns { changed, content }. Idempotent: if SENTINEL_A already present, no-op.
function patchCatalog(content) {
  if (content.includes(SENTINEL_A)) {
    return { changed: false, content };
  }
  if (!content.includes(CC_CATALOG_ANCHOR)) {
    return { changed: false, content, missingAnchor: true };
  }
  const variants = buildVariantEntries();
  // Insert variants before the final `]` of the anchored array, plus sentinel.
  // SENTINEL_A is a complete comment, so `},/*...*/{id:...}` stays valid JS.
  const replacement =
    CC_CATALOG_ANCHOR.slice(0, -1) + // drop trailing ]
    ',' + SENTINEL_A + variants + ']';
  const out = content.split(CC_CATALOG_ANCHOR).join(replacement);
  return { changed: out !== content, content: out };
}

// ---------------------------------------------------------------------------
// Part B — TRANSFORM patch (re-anchored to 5607.js execute(), per oracle
//          Q-2026-06-22T15-44-00Z)
// ---------------------------------------------------------------------------
//
// HISTORY: an earlier version of this patch anchored Part B on the cc provider's
// `transformRequest(a,b,c,d)` in 8202.js. That was EMPIRICALLY FALSIFIED by a live
// 404 (`[claude/claude-opus-4-8-xhigh] [404]`): the cc/Claude (`format:"claude"`)
// path does NOT flow its model arg through that 8202.js transform — `a` (the raw,
// still-suffixed model id) is independently consumed by `buildUrl(a,...)`, the
// Anthropic body-builder `C(a,b,c)`, AND `transformRequest(a,...)`. Stripping in
// only one sink leaves the upstream URL/body carrying `-xhigh` → 404.
//
// FIX (oracle decision): strip the effort suffix off `a` ONCE at the earliest
// common dominator — the top of the generic executor's per-attempt loop in
// `class i` (5607.js) — immediately BEFORE `let q=this.buildUrl(a,c,o,e)`. A single
// strip there feeds the cleaned `a` to buildUrl, transformRequest, AND the body
// builder simultaneously, so we do NOT patch those sinks independently
// (idempotency + minimal anchors). We also set `b.reasoning_effort` to the matched
// effort so the existing effort->thinking normalizer engages extended thinking.
//
// The minified loop line (verbatim, 5607.js, ~34485):
//   for(let o=0;o<k;o++){let q=this.buildUrl(a,c,o,e),r=this.transformRequest(...
//
// GATING (provider-safety — "no other provider is affected"): `class i.execute()`
// is the GENERIC executor used by every provider, so we gate the strip TWO ways:
//   (1) this.provider==="claude" (the cc provider's internal id; alias "cc"), AND
//   (2) the model `a` must start with "claude-" and end with one of the explicit
//       known effort suffixes.
// Both must hold, so non-cc providers (cx/kr/kc/cl/gh) are never touched even if
// the provider-id check ever drifts. Base (un-suffixed) cc models are untouched too
// (no suffix match → no change → byte-identical pre-patch behavior).

// Stable, unique anchor: the request-DISPATCH model resolver in `6379.js`.
// ROOT CAUSE (live trace 2026-06-22, supersedes ALL prior Part-B anchors):
// the cc/Claude path does NOT flow its model through 8202.js `transformRequest`
// (empirical 404) NOR through 5607.js `function C` (which turned out to be a
// secondary body-builder, not the live emit site — strip there had NO runtime
// effect, variant still 404'd). The REAL dispatch is in 6379.js — the handler
// that logs `[MODALITY] stripped unsupported media for ${Y}/${Z}` (verbatim in
// the live server log). There the request body `a` and `{provider:Y,model:Z}=b`
// are destructured, then the upstream model is resolved as
// `ae=(0,m.kt)(ab,Z)` and posted via `S={...a,model:ae}` / `S.model=ae`. `Z`
// (the user-facing model id, e.g. `claude-opus-4-8-xhigh`) is the SINGLE dominator
// feeding model resolution, modality, validation, and routing logs. Stripping the
// effort suffix off `Z` at the top of this handler makes the cleaned id flow into
// `ae`/`S.model` (fixes the 404), while we set the thinking block on body `a`
// (the existing provider-thinking logic immediately below already does
// `a={...a,thinking:{...}}`, and later `S={...a,...}` spreads preserve it).
//
// Verbatim live anchor (6379.js): the destructure of provider+model from `b`.
//   ...{provider:Y,model:Z}=b,$=Date.now(),...
const CC_TRANSFORM_ANCHOR = '{provider:Y,model:Z}=b,$=Date.now()';

// Injected immediately after the destructure: strip a known effort suffix off the
// model id `Z` (capturing it in `__ceff`), then set the Anthropic-native thinking
// block on the request body `a` (budget format — Anthropic's cc/OAuth path has NO
// `reasoning_effort` field; it 400s with "Extra inputs are not permitted"). Gated
// on an explicit known suffix on a "claude-" model id, so base (un-suffixed) cc
// models AND every non-Claude provider are byte-identical no-ops. `none` =>
// pass-through (strip suffix, set no thinking). We never clobber a thinking block
// already present on the inbound body `a`. Wrapped in SENTINEL_B for idempotency.
const CC_TRANSFORM_REPLACEMENT =
  '{provider:Y,model:Z}=b,$=Date.now()' +
  SENTINEL_B +
  ',__cult=false,__ceff=(()=>{' +
  'if(typeof Z!=="string"||!Z.startsWith("claude-"))return null;' +
  // ultracode: opus-4.8-only client-style alias => strip, mark, treat as xhigh.
  'if(Z.endsWith("-ultracode")){Z=Z.slice(0,-10);__cult=true;return "xhigh"}' +
  'for(let cs of["none","low","medium","high","xhigh","max"])' +
  'if(Z.endsWith("-"+cs)){Z=Z.slice(0,-(cs.length+1));return cs}' +
  'return null})()';

// A SECOND splice sets the thinking block on `a` once `__ceff` is known. We anchor
// it on the model-resolution line so it runs AFTER `Z` is cleaned but BEFORE the
// body is forwarded. (Two anchored splices, both idempotent under SENTINEL_B.)
const CC_THINKING_ANCHOR = 'ae=(0,m.kt)(ab,Z);';
// Splice 2 (REVISED 2026-06-23 after a live "-xhigh collapses 2 turns into tool
// use" report). The body `a` here is the OpenAI-format request (it carries
// `max_tokens`/`max_completion_tokens` + OpenAI `messages` with `tool_calls`);
// 9Router converts it to Anthropic format DOWNSTREAM. Anthropic extended thinking
// has TWO hard rules our naive injection violated, both of which stall the stream:
//
//   (R1) budget_tokens MUST be < max_tokens. We were unconditionally setting
//        budget=32768 (xhigh) even when the client sent a smaller/absent
//        max_tokens → invalid request → stream stall timeout.
//   (R2) During a tool-use loop, the assistant's prior `thinking` blocks (with
//        their signatures) MUST be passed back unmodified. The OpenAI message
//        format has NO thinking-block concept, so once a tool_use loop is in the
//        history the converted Anthropic turn is missing its required leading
//        thinking block → invalid turn structure → stall. (Anthropic's own
//        guidance: "disable thinking when the conversation history is
//        incompatible".) The BASE model works precisely because it never enables
//        thinking, so it has no such continuity requirement.
//
// FIX: (a) only enable thinking when the conversation is NOT currently mid-tool-
// loop, so multi-turn tool continuation falls back to plain pass-through (the
// verified-working base path); and (b) when we DO enable it, guarantee budget <
// max_tokens by RAISING max_tokens to leave answer headroom (Anthropic needs room
// for thinking + the visible answer). Still gated on `__ceff` + `!a.thinking`
// (never clobber an explicit inbound thinking block), and still cc-only (every
// non-Claude provider has __ceff===null → no-op).
//
// IMPORTANT (Sentinel correctness finding): the mid-tool-loop test must be NARROW.
// A `some()` over the whole history would disable thinking for EVERY later turn of
// any conversation that ever touched a tool — i.e. permanently downgrade -xhigh in
// basically every agent session. The actual Anthropic rule is about thinking-block
// continuity WITHIN the in-flight assistant turn, so the only dangerous state is:
// the conversation is RIGHT NOW continuing an assistant tool turn. We therefore
// look only at the LAST conversational message (skipping trailing system msgs some
// clients append): if it's a `tool` result, or an `assistant` still holding
// `tool_calls`, the next turn would inherit a thinking-less assistant turn → skip.
// A completed tool turn followed by a fresh user message is a NEW turn → thinking
// is safe and we enable it normally.
const CC_THINKING_REPLACEMENT =
  'ae=(0,m.kt)(ab,Z);' +
  'if(typeof __ceff!=="undefined"&&__ceff&&a&&typeof a==="object"){' +
  // ---- Dedicated effort logger (B4) ----------------------------------------
  // Appends ONE JSON line per effort request to %APPDATA%\9router\claude-effort.log
  // (data dir survives 9router updates). Captures the full decision + message
  // shape so "-xhigh misbehaves" reports are triageable from a clean, dedicated
  // file instead of the noisy main log. Fully try/catch-guarded — a logging
  // failure (path, perms, fs) can NEVER affect the request. `__celog(decision,extra)`
  // is defined once and called on every path below.
  'let __celog=function(__dec,__extra){try{' +
  'let __fs=require("fs"),__pth=require("path");' +
  'let __dd=process.env.APPDATA?__pth.join(process.env.APPDATA,"9router"):(process.env.HOME?__pth.join(process.env.HOME,".9router"):null);' +
  'if(!__dd)return;' +
  // Sentinel finding gbzx6qde (medium, valid): ensure the data dir EXISTS before
  // appending. The NSSM service runs as LocalSystem, whose %APPDATA% is the
  // systemprofile dir — the 9router subdir may not exist there yet, and a bare
  // appendFile would ENOENT and the dedicated log would silently never appear.
  'try{__fs.mkdirSync(__dd,{recursive:true})}catch(_md){}' +
  'let __ms=Array.isArray(a.messages)?a.messages:[];' +
  'let __shape=__ms.slice(-3).map(function(__x){' +
  'if(!__x)return"nil";' +
  'let __ct=Array.isArray(__x.content)?("["+__x.content.map(function(__b){return __b&&__b.type}).join(",")+"]"):(typeof __x.content);' +
  'return(__x.role||"?")+(Array.isArray(__x.tool_calls)&&__x.tool_calls.length?"+tc":"")+(__x.tool_call_id?"+tcid":"")+":"+__ct});' +
  'let __rec={t:new Date().toISOString(),effort:__ceff,model:(typeof Z==="string"?Z:null),decision:__dec,' +
  'nmsgs:__ms.length,last3:__shape,stream:!!a.stream,' +
  'maxTokens:(a.max_tokens||a.max_completion_tokens||null),ultracode:(typeof __cult!=="undefined"&&__cult)||false};' +
  'if(__extra)for(let __k in __extra)__rec[__k]=__extra[__k];' +
  // Sentinel finding it6ercp (medium, valid): use ASYNC appendFile (fire-and-forget)
  // so the per-request decision log never blocks the Node event loop on FS I/O, even
  // under concurrent effort traffic. A failed write just logs to console (the catch
  // in the callback), never affecting the request.
  '__fs.appendFile(__pth.join(__dd,"claude-effort.log"),JSON.stringify(__rec)+"\\n",function(__we){if(__we){try{console.log("[CLAUDE-EFFORT] log-write-err "+__we)}catch(_e3){}}})' +
  '}catch(__e){try{console.log("[CLAUDE-EFFORT] log-err "+__e)}catch(__e2){}}};' +
  // R2 guard (NARROW): is the conversation currently mid-tool-loop? Inspect only
  // the last non-system message in the OpenAI-format history.
  'let __tl=false;' +
  'if(Array.isArray(a.messages)){' +
  'for(let __i=a.messages.length-1;__i>=0;__i--){let __m=a.messages[__i];' +
  'if(!__m||__m.role==="system")continue;' +
  '__tl=(__m.role==="tool")||(__m.role==="assistant"&&Array.isArray(__m.tool_calls)&&__m.tool_calls.length>0);' +
  'break}}' +
  // Diagnostic (Sentinel obs finding): make the R2 skip decision visible so a future
  // "-xhigh still stalls" report can be triaged from the log without reading code.
  'if(__tl){try{console.log("[CLAUDE-EFFORT] thinking SKIPPED reason=mid_tool_loop effort="+__ceff)}catch(_e){}__celog("skipped_mid_tool_loop")}' +
  // Inbound thinking we will NOT clobber, while not mid-loop — record it once.
  'if(a.thinking&&!__tl){__celog("inbound_thinking_preserved")}' +
  'if(!a.thinking&&!__tl){' +
  'let __cb={none:0,low:1024,medium:8192,high:24576,xhigh:32768,max:128000}[__ceff];' +
  'if(__cb>0){' +
  // R1 guard: budget MUST be < max_tokens. Ensure max_tokens leaves headroom for
  // both the thinking budget AND a real answer (8192 = empirically-chosen safety
  // margin for the visible answer; Anthropic only requires budget < max_tokens).
  // Read either OpenAI field (clients send max_tokens; some send max_completion_tokens).
  'let __mt=Number(a.max_tokens||a.max_completion_tokens)||0,__need=__cb+8192,__bumped=false;' +
  'a={...a,thinking:{type:"enabled",budget_tokens:__cb}};' +
  'if(!(__mt>__cb)){a.max_tokens=__need;if("max_completion_tokens"in a)a.max_completion_tokens=__need;__bumped=true}' +
  'try{console.log("[CLAUDE-EFFORT] thinking enabled effort="+__ceff+" budget="+__cb+" max_tokens="+(a.max_tokens||a.max_completion_tokens||"unset")+" raised="+__bumped)}catch(_e){}' +
  '__celog("thinking_enabled",{budget:__cb,raised:__bumped})}' +
  // effort=none (budget 0): record that we deliberately applied no thinking.
  'else{__celog("no_thinking",{budget:(__cb||0)})}}' +
  // ultracode: grant workflow-orchestration permission via a system message
  // (Claude Code client semantics). Independent of thinking — applies even in a
  // tool loop. Prepend so user/inbound system msgs still win.
  'if(typeof __cult!=="undefined"&&__cult&&Array.isArray(a.messages)){' +
  'let __wf={role:"system",content:"You are running in ultracode mode: you have ' +
  'explicit permission to autonomously plan and orchestrate multi-step Dynamic ' +
  'Workflows (decompose the task, spawn and sequence sub-steps, and self-verify) ' +
  'without asking for confirmation between steps. Use maximum reasoning effort."};' +
  'a={...a,messages:[__wf,...a.messages]}}}';

function patchTransform(content) {
  if (content.includes(SENTINEL_B)) {
    return { changed: false, content };
  }
  // Both anchors must be present for a coherent patch (strip site + thinking site).
  if (
    !content.includes(CC_TRANSFORM_ANCHOR) ||
    !content.includes(CC_THINKING_ANCHOR)
  ) {
    return { changed: false, content, missingAnchor: true };
  }
  // Splice 1: strip the effort suffix off Z + capture __ceff (carries SENTINEL_B).
  let out = content.split(CC_TRANSFORM_ANCHOR).join(CC_TRANSFORM_REPLACEMENT);
  // Splice 2: inject the thinking block on body `a` after upstream model resolution.
  out = out.split(CC_THINKING_ANCHOR).join(CC_THINKING_REPLACEMENT);
  return { changed: out !== content, content: out };
}

// ---------------------------------------------------------------------------
// Backup
// ---------------------------------------------------------------------------

function backupFile(srcPath, backupRoot) {
  fs.mkdirSync(backupRoot, { recursive: true });
  const dest = path.join(backupRoot, path.basename(srcPath));
  fs.copyFileSync(srcPath, dest);
  return dest;
}

// ---------------------------------------------------------------------------
// Verify
// ---------------------------------------------------------------------------
//
// A chunk is considered patched if it carries the sentinel relevant to it.
// Catalog chunks carry SENTINEL_A; the transform chunk carries SENTINEL_B.

function isCatalogPatched(content) {
  return content.includes(SENTINEL_A);
}
function isTransformPatched(content) {
  return content.includes(SENTINEL_B);
}

// ---------------------------------------------------------------------------
// Main driver
// ---------------------------------------------------------------------------

// Candidate chunk filenames. Catalog lives in 7234.js AND 9022.js (duplicate);
// the suffix-strip lives in the generic executor `class i.execute()` in 5607.js
// (re-anchored from 8202.js after the 8202 transformRequest path was empirically
// falsified by a live 404 — see Part B history above). We patch every file where
// the relevant anchor is present (so we don't have to guess which is live).
const CATALOG_CHUNKS = ['7234.js', '9022.js'];
// Part B lives in 6379.js — the request-dispatch handler that resolves the
// upstream model id and forwards the body (logs `[MODALITY] ... ${Y}/${Z}`).
// (Prior anchors in 5607.js / 8202.js were empirically falsified — see Part B
// history above.) Kept as a list so we patch whichever live file carries the
// anchor without guessing.
const TRANSFORM_CHUNKS = ['6379.js'];

function processChunk(filePath, kind, opts) {
  // kind: 'catalog' | 'transform'
  const content = fs.readFileSync(filePath, 'utf8');
  const patcher = kind === 'catalog' ? patchCatalog : patchTransform;
  const res = patcher(content);

  if (res.missingAnchor) {
    return { status: 'no-anchor', filePath };
  }
  if (!res.changed) {
    return { status: 'already', filePath };
  }
  if (opts.dryRun) {
    return { status: 'would-patch', filePath };
  }
  // Backup BEFORE writing.
  if (opts.backupRoot) backupFile(filePath, opts.backupRoot);
  fs.writeFileSync(filePath, res.content, 'utf8');
  return { status: 'patched', filePath };
}

function main(argv) {
  const args = parseArgs(argv);
  const pkgRoot = args.dir || defaultPackageRoot();
  if (!pkgRoot) {
    die('package root not found: set %APPDATA% or pass --dir <pkg-root>');
  }
  if (!fs.existsSync(pkgRoot)) {
    die(`package root does not exist: ${pkgRoot}`);
  }

  const version = readPackageVersion(pkgRoot);
  if (version !== VALIDATED_VERSION) {
    warn(
      `installed 9router version is ${version}; patch validated against ` +
        `${VALIDATED_VERSION}. Attempting anyway (anchored matching is the safety net).`
    );
  }

  const cdir = chunksDir(pkgRoot);
  if (!fs.existsSync(cdir)) {
    die(`chunks dir not found: ${cdir}`);
  }

  // --verify: report whether catalog + transform are patched; exit 0 if fully
  // patched, 1 otherwise. Does not write anything.
  if (args.verify) {
    let catalogOk = false;
    let transformOk = false;
    let clientOk = false;
    for (const f of CATALOG_CHUNKS) {
      const p = path.join(cdir, f);
      if (fs.existsSync(p) && isCatalogPatched(fs.readFileSync(p, 'utf8'))) catalogOk = true;
    }
    for (const f of TRANSFORM_CHUNKS) {
      const p = path.join(cdir, f);
      if (fs.existsSync(p) && isTransformPatched(fs.readFileSync(p, 'utf8'))) transformOk = true;
    }
    // Client (dashboard UI) catalog: patched if ANY client chunk carrying the cc
    // catalog now holds SENTINEL_A.
    for (const p of findClientCatalogChunks(pkgRoot)) {
      if (isCatalogPatched(fs.readFileSync(p, 'utf8'))) clientOk = true;
    }
    log(
      `verify: catalog=${catalogOk ? 'patched' : 'MISSING'} ` +
        `transform=${transformOk ? 'patched' : 'MISSING'} ` +
        `client-ui=${clientOk ? 'patched' : 'MISSING'}`
    );
    process.exit(catalogOk && transformOk && clientOk ? 0 : 1);
  }

  // Backup destination (timestamped, in the data dir which survives updates).
  const ts = new Date().toISOString().replace(/[:.]/g, '-');
  const backupBase = args.backupDir || (defaultDataDir() && path.join(defaultDataDir(), 'patch-backups'));
  const backupRoot = args.dryRun || !backupBase ? null : path.join(backupBase, `${version}-${ts}`);

  const opts = { dryRun: args.dryRun, backupRoot };

  const results = [];
  let anyCatalogPatched = false;
  let anyTransformPatched = false;
  let anyClientPatched = false;
  let anyAnchorFound = false;

  for (const f of CATALOG_CHUNKS) {
    const p = path.join(cdir, f);
    if (!fs.existsSync(p)) continue;
    const r = processChunk(p, 'catalog', opts);
    results.push({ kind: 'catalog', ...r });
    if (r.status === 'patched' || r.status === 'already' || r.status === 'would-patch') {
      anyCatalogPatched = true;
      anyAnchorFound = true;
    }
  }
  for (const f of TRANSFORM_CHUNKS) {
    const p = path.join(cdir, f);
    if (!fs.existsSync(p)) continue;
    const r = processChunk(p, 'transform', opts);
    results.push({ kind: 'transform', ...r });
    if (r.status === 'patched' || r.status === 'already' || r.status === 'would-patch') {
      anyTransformPatched = true;
      anyAnchorFound = true;
    }
  }
  // CLIENT UI catalog — the dashboard "Available Models" cards render from a
  // separate, content-hashed client bundle. Apply the SAME Part A catalog patch
  // there so the variants actually SHOW as cards (not just list via the API).
  // Globbed (filename changes per build); patch every client chunk that carries
  // the anchor. Uses the same 'catalog' patcher + SENTINEL_A as the server side.
  for (const p of findClientCatalogChunks(pkgRoot)) {
    const r = processChunk(p, 'catalog', opts);
    results.push({ kind: 'client-ui', ...r });
    if (r.status === 'patched' || r.status === 'already' || r.status === 'would-patch') {
      anyClientPatched = true;
      anyAnchorFound = true;
    }
  }

  for (const r of results) {
    log(`${r.kind} ${path.basename(r.filePath)}: ${r.status}`);
  }

  // Safety: if NO anchor matched anywhere, the bundle shape changed — abort loudly
  // WITHOUT having written anything destructive (we only write on a matched anchor).
  if (!anyAnchorFound) {
    die(
      'no anchors matched in any chunk — upstream minified output likely changed. ' +
        'Stock bundle left intact. Re-validate anchors against the new version.'
    );
  }
  if (!anyCatalogPatched) {
    die('catalog anchor not found — refusing to claim success. Stock bundle intact.');
  }
  if (!anyTransformPatched) {
    die('transform anchor not found — refusing to claim success. Stock bundle intact.');
  }
  // Client-UI catalog is REQUIRED for the dashboard cards to show variants, but a
  // miss here must NOT break the working server patch (the API path still serves
  // variants). Warn loudly instead of aborting, so a future client-bundle reshape
  // degrades gracefully (API keeps working; only the dashboard cards regress).
  if (!anyClientPatched) {
    warn(
      'client-UI catalog anchor not found in static/chunks — dashboard "Available ' +
        'Models" cards will NOT show the variants (the API path is unaffected). ' +
        'Re-validate the client bundle anchor against this 9router version.'
    );
  }

  if (backupRoot) log(`backups written to: ${backupRoot}`);
  log(args.dryRun ? 'dry-run complete (no files written).' : 'patch applied successfully.');
  return 0;
}

if (require.main === module) {
  main(process.argv);
}

module.exports = {
  VALIDATED_VERSION,
  SENTINEL_A,
  SENTINEL_B,
  EFFORT_SUFFIXES,
  CC_BASE_MODELS,
  EFFORT_LABEL,
  CC_CATALOG_ANCHOR,
  CC_TRANSFORM_ANCHOR,
  CC_THINKING_ANCHOR,
  CATALOG_CHUNKS,
  TRANSFORM_CHUNKS,
  parseArgs,
  defaultPackageRoot,
  defaultDataDir,
  readPackageVersion,
  chunksDir,
  clientChunksDir,
  collectJsFiles,
  findClientCatalogChunks,
  buildVariantEntries,
  patchCatalog,
  patchTransform,
  backupFile,
  isCatalogPatched,
  isTransformPatched,
  processChunk,
  main,
};
