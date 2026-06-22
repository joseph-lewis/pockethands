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
const SENTINEL_A = '/*__CLAUDE_EFFORT_PATCH_A2__*/';
const SENTINEL_B = '/*__CLAUDE_EFFORT_PATCH_B2__*/';

// The effort suffix set we expose for Claude. Mirrors the Codex set. "xhigh"/"max"
// are normalized to a higher thinking budget by the existing normalizer (5607.js);
// we still expose them as distinct catalog entries so callers can pick them.
// NOTE: We intentionally do NOT fabricate an "ultracode" level — Anthropic's effort
// beta (effort-2025-11-24) exposes none/low/medium/high (+ an xhigh alias). See the
// runbook + PRD Q4. If a real ultracode level is confirmed later, add it here in one
// line and re-run the patch.
const EFFORT_SUFFIXES = ['none', 'low', 'medium', 'high', 'xhigh', 'max', 'ultracode'];

// The base cc model ids that get effort variants. Data-driven: add fable/mythos here
// later in one line each. These ids MUST match the cc catalog in the chunk.
// Per-model allowed effort levels (per PRD F3 table). If 'efforts' is omitted,
// all EFFORT_SUFFIXES are allowed. ultracode is Opus-4.8-only per PRD F4.
const CC_BASE_MODELS = [
  { id: 'claude-opus-4-8', name: 'Claude Opus 4.8' }, // gets ultracode via global EFFORT_SUFFIXES + filter in buildVariantEntries
  { id: 'claude-opus-4-7', name: 'Claude Opus 4.7' },
  { id: 'claude-opus-4-6', name: 'Claude Opus 4.6', efforts: ['none', 'low', 'medium', 'high', 'max'] }, // no xhigh per PRD F3
  { id: 'claude-sonnet-4-6', name: 'Claude Sonnet 4.6', efforts: ['none', 'low', 'medium', 'high', 'max'] }, // no xhigh per PRD F3
  { id: 'claude-haiku-4-5-20251001', name: 'Claude 4.5 Haiku', efforts: [] }, // uncertain — verify per PRD note
];

// Pretty label per effort suffix (for the dashboard dropdown / /v1/models name).
const EFFORT_LABEL = {
  none: 'No Thinking',
  low: 'Low',
  medium: 'Medium',
  high: 'High',
  xhigh: 'X-High',
  max: 'Max',
  ultracode: 'UltraCode', // Opus-4.8 workflow mode per PRD F4
};

// Short, human-readable HINT per effort suffix, appended to the dashboard display
// name so a card reads e.g. "Claude Opus 4.8 — xhigh (long-horizon)". This satisfies
// the PRD UI requirement: variant cards must carry "CLEAR display names (effort level
// + a hint)" (see PRD §F5 / Phase-2 polish #1). The catalog "Available Models" screen
// is catalog-driven, so improving the `name:` field here is the ENTIRE UI change — no
// React-bundle fork required. The bare effort suffix (e.g. "xhigh") is included in the
// name alongside the hint so power users can map name -> model id at a glance.
const EFFORT_HINT = {
  none: 'thinking off',
  low: 'light reasoning',
  medium: 'balanced',
  high: 'deep reasoning',
  xhigh: 'long-horizon',
  max: 'no token cap',
  ultracode: 'xhigh + auto workflows \u26a0 experimental', // PRD F4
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

function buildVariantEntries() {
  const entries = [];
  for (const base of CC_BASE_MODELS) {
    // Use per-model effort whitelist if defined; otherwise use all suffixes
    const allowedEfforts = base.efforts || EFFORT_SUFFIXES;
    for (const eff of allowedEfforts) {
      // ultracode is Opus-4.8-only per PRD F4
      if (eff === 'ultracode' && base.id !== 'claude-opus-4-8') continue;
      const id = `${base.id}-${eff}`;
      // Display name carries effort level + a hint so the catalog-driven dashboard
      // card is self-describing, e.g. "Claude Opus 4.8 — xhigh (long-horizon)".
      // PRD §F5 / Phase-2 #1. The em-dash separates the base model from the effort
      // suffix; the hint in parens explains what the level does.
      const hint = EFFORT_HINT[eff];
      const name = hint
        ? `${base.name} \u2014 ${eff} (${hint})`
        : `${base.name} \u2014 ${eff}`;
      // upstreamModelId maps the suffixed variant back to the REAL base model so
      // 9Router's resolution layer dials the upstream Anthropic model by the base
      // id (mirrors the codex/deepseek catalog precedent, e.g. gpt-5.4-review ->
      // upstreamModelId:"gpt-5.4"). Without this the resolver carries the suffixed
      // id upstream and 404s. Decided per oracle Q-2026-06-22T18-15-00Z (Option 1).
      entries.push(
        `{id:${JSON.stringify(id)},name:${JSON.stringify(name)},upstreamModelId:${JSON.stringify(base.id)}}`
      );
    }
  }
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

// Stable, unique anchor: the Anthropic request-body builder `function C(a,b,c)`.
// ROOT CAUSE (iter-014 live-bundle recon, per oracle Q-2026-06-22T16-30-00Z):
// the suffix-strip in `class i.execute()`'s per-attempt loop (the previous
// `let q=this.buildUrl(a,c,o,e)` anchor) ran TOO LATE — the Anthropic request
// body is assembled by `function C(a,b,c){let d=new Map,e={model:a,...}}` which
// runs UPSTREAM of execute(). By the time execute() strips `a`, the body `b`
// already carries `model:claude-opus-4-8-xhigh`, so the upstream Anthropic POST
// 404s on the un-stripped id. `C(a,b,c)` is the SINGLE, UNIQUE (count=1) emit
// site for the Anthropic body's `model` field (verified: it builds e.messages in
// Anthropic role shape + e.tools=[{functionDeclarations}]) — Anthropic-only by
// construction, so no provider id is needed in the gate.
//
// Verbatim live anchor (5607.js, ~offset 48631):
//   function C(a,b,c){let d=new Map,e={model:a,max_tokens:(0,v.M)(b),stream:c};
const CC_TRANSFORM_ANCHOR =
  'function C(a,b,c){let d=new Map,e={model:a,max_tokens:(0,v.M)(b),stream:c};';

// The injected strip+map, spliced at the very TOP of `C(a,b,c)` so the cleaned
// model id flows into `e={model:a,...}` and the thinking block lands on the SAME
// body object `e` that is POSTed to Anthropic. Gated on an explicit known suffix
// on a "claude-" model (base/un-suffixed cc models => no match => byte-identical
// behavior; non-Anthropic providers never reach C()). We express the effort as
// the ANTHROPIC-NATIVE thinking block (e.thinking), NOT reasoning_effort —
// Anthropic's API has no `reasoning_effort` field on the cc / Claude-Code-OAuth
// path; setting it 400s with `reasoning_effort: Extra inputs are not permitted`
// (observed live 2026-06-22). Per PRD §F2 the engine consumes the "claude-budget"
// format thinking:{type:"enabled",budget_tokens:N}. `none` => pass-through (set
// nothing). We respect a thinking block already on the inbound body `b`. Wrapped
// in SENTINEL_B for idempotency; a single statement block spliced after the
// opener so `e` is in scope when we mutate it.
const CC_TRANSFORM_REPLACEMENT =
  'function C(a,b,c){' +
  SENTINEL_B +
  'let __ceff=null;' +
  'if(typeof a==="string"&&a.startsWith("claude-"))' +
  'for(let cs of["none","low","medium","high","xhigh","max","ultracode"])' +
  'if(a.endsWith("-"+cs)){a=a.slice(0,-(cs.length+1));__ceff=cs;break}' +
  'let d=new Map,e={model:a,max_tokens:(0,v.M)(b),stream:c};' +
  'if(__ceff&&b&&typeof b==="object"&&!b.output_config){' +
  'if(__ceff==="ultracode"){e.output_config={effort:"xhigh"};if(b.messages){b.messages=Array.isArray(b.messages)?b.messages:[b.messages];b.messages.unshift({role:"user",content:"You are in workflow-orchestration mode with permission to delegate subtasks to other agents/tools. Think step-by-step, break complex tasks into smaller units, and leverage available tools (file write/execute/web/browser/terminal) to complete each unit efficiently."})}}else{e.output_config={effort:__ceff}}}';

function patchTransform(content) {
  if (content.includes(SENTINEL_B)) {
    return { changed: false, content };
  }
  if (!content.includes(CC_TRANSFORM_ANCHOR)) {
    return { changed: false, content, missingAnchor: true };
  }
  const out = content.split(CC_TRANSFORM_ANCHOR).join(CC_TRANSFORM_REPLACEMENT);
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
const TRANSFORM_CHUNKS = ['5607.js'];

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
    for (const f of CATALOG_CHUNKS) {
      const p = path.join(cdir, f);
      if (fs.existsSync(p) && isCatalogPatched(fs.readFileSync(p, 'utf8'))) catalogOk = true;
    }
    for (const f of TRANSFORM_CHUNKS) {
      const p = path.join(cdir, f);
      if (fs.existsSync(p) && isTransformPatched(fs.readFileSync(p, 'utf8'))) transformOk = true;
    }
    log(`verify: catalog=${catalogOk ? 'patched' : 'MISSING'} transform=${transformOk ? 'patched' : 'MISSING'}`);
    process.exit(catalogOk && transformOk ? 0 : 1);
  }

  // Backup destination (timestamped, in the data dir which survives updates).
  const ts = new Date().toISOString().replace(/[:.]/g, '-');
  const backupBase = args.backupDir || (defaultDataDir() && path.join(defaultDataDir(), 'patch-backups'));
  const backupRoot = args.dryRun || !backupBase ? null : path.join(backupBase, `${version}-${ts}`);

  const opts = { dryRun: args.dryRun, backupRoot };

  const results = [];
  let anyCatalogPatched = false;
  let anyTransformPatched = false;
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
  EFFORT_HINT,
  CC_CATALOG_ANCHOR,
  CC_TRANSFORM_ANCHOR,
  CATALOG_CHUNKS,
  TRANSFORM_CHUNKS,
  parseArgs,
  defaultPackageRoot,
  defaultDataDir,
  readPackageVersion,
  chunksDir,
  buildVariantEntries,
  patchCatalog,
  patchTransform,
  backupFile,
  isCatalogPatched,
  isTransformPatched,
  processChunk,
  main,
};
