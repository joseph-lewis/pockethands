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
 *   Part B — TRANSFORM: in the cc provider's transformRequest, strip the effort
 *            suffix off the model name and re-express it as reasoning_effort BEFORE
 *            the body is encoded upstream (chunk 8202.js). This mirrors the verbatim
 *            Codex transform and feeds the existing effort->thinking normalizer.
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
const SENTINEL_B = '/*__CLAUDE_EFFORT_PATCH_B__*/';

// The effort suffix set we expose for Claude. Mirrors the Codex set. "xhigh"/"max"
// are normalized to a higher thinking budget by the existing normalizer (5607.js);
// we still expose them as distinct catalog entries so callers can pick them.
// NOTE: We intentionally do NOT fabricate an "ultracode" level — Anthropic's effort
// beta (effort-2025-11-24) exposes none/low/medium/high (+ an xhigh alias). See the
// runbook + PRD Q4. If a real ultracode level is confirmed later, add it here in one
// line and re-run the patch.
const EFFORT_SUFFIXES = ['none', 'low', 'medium', 'high', 'xhigh', 'max'];

// The base cc model ids that get effort variants. Data-driven: add fable/mythos here
// later in one line each. These ids MUST match the cc catalog in the chunk.
const CC_BASE_MODELS = [
  { id: 'claude-opus-4-8', name: 'Claude Opus 4.8' },
  { id: 'claude-opus-4-7', name: 'Claude Opus 4.7' },
  { id: 'claude-sonnet-4-6', name: 'Claude Sonnet 4.6' },
  { id: 'claude-haiku-4-5-20251001', name: 'Claude 4.5 Haiku' },
];

// Pretty label per effort suffix (for the dashboard dropdown / /v1/models name).
const EFFORT_LABEL = {
  none: 'No Thinking',
  low: 'Low',
  medium: 'Medium',
  high: 'High',
  xhigh: 'X-High',
  max: 'Max',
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
    for (const eff of EFFORT_SUFFIXES) {
      const id = `${base.id}-${eff}`;
      const name = `${base.name} (${EFFORT_LABEL[eff] || eff})`;
      entries.push(`{id:${JSON.stringify(id)},name:${JSON.stringify(name)}}`);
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
// Part B — TRANSFORM patch
// ---------------------------------------------------------------------------
//
// The cc provider's transformRequest is (verbatim, minified, in 8202.js):
//   transformRequest(a,b,c,d){let e=b.messages||[],f=b.tools||[],
//     g=b.reasoning_effort||null,i=d?.rawHeaders?.["user-agent"]||"",
//     j=i.includes("claude-cli")||i.includes("claude-code")||i.includes("Claude Code");
//     return(0,h.yI)(e,a,f,g,j)}
//
// `a` is the model id; `g` is reasoning_effort. We mirror the Codex transform:
// strip a known effort suffix off `a`, and if found, override `g` with that effort
// (unless the caller already set reasoning_effort explicitly — then respect theirs).
// This leaves the BASE model path completely untouched (no suffix -> no change ->
// identical behavior to pre-patch, satisfying the regression criterion).

const CC_TRANSFORM_ANCHOR =
  'transformRequest(a,b,c,d){let e=b.messages||[],f=b.tools||[],' +
  'g=b.reasoning_effort||null,i=d?.rawHeaders?.["user-agent"]||"",' +
  'j=i.includes("claude-cli")||i.includes("claude-code")||i.includes("Claude Code");' +
  'return(0,h.yI)(e,a,f,g,j)}';

// The injected suffix-strip. Runs immediately after the original `let ...;` block,
// before the encode call. Uses the SAME suffix list as the catalog. We mutate the
// local `a` (model) and `g` (effort). Wrapped with sentinel for idempotency.
const CC_TRANSFORM_REPLACEMENT =
  'transformRequest(a,b,c,d){let e=b.messages||[],f=b.tools||[],' +
  'g=b.reasoning_effort||null,i=d?.rawHeaders?.["user-agent"]||"",' +
  'j=i.includes("claude-cli")||i.includes("claude-code")||i.includes("Claude Code");' +
  SENTINEL_B +
  'for(let s of["none","low","medium","high","xhigh","max"])' +
  'if(typeof a==="string"&&a.endsWith(`-${s}`)){a=a.slice(0,-(s.length+1));' +
  'g=g||s;break}' +
  'return(0,h.yI)(e,a,f,g,j)}';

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
// transform lives in 8202.js. We patch every file where the relevant anchor is
// present (so we don't have to guess which is live — patch all that match).
const CATALOG_CHUNKS = ['7234.js', '9022.js'];
const TRANSFORM_CHUNKS = ['8202.js'];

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
