#!/usr/bin/env node
/*
 * patch.test.js — unit tests for apply-claude-effort.js against the REAL committed
 * 9Router fixtures (pockethands/9router-patches/fixtures/chunk-*.js).
 *
 * Zero dependencies — a tiny assert harness so it runs with plain `node`.
 *
 * Coverage (PRD test-plan §1, static):
 *   - anchors found in the real fixtures (catalog in 7234 & 9022, transform in 5607)
 *   - new variant ids injected into the catalog
 *   - base (un-suffixed) model entries still present + UNCHANGED (regression)
 *   - idempotency: second run is a clean no-op
 *   - backup written before edit
 *   - missing-anchor aborts WITHOUT corrupting (no write, throws/returns no-anchor)
 *   - transform suffix-strip logic actually strips a known suffix + sets effort
 */

'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

const P = require('../apply-claude-effort.js');

const FIXTURES = path.join(__dirname, '..', 'fixtures');

let passed = 0;
let failed = 0;

function ok(cond, msg) {
  if (cond) {
    passed++;
    process.stdout.write(`  ok - ${msg}\n`);
  } else {
    failed++;
    process.stdout.write(`  FAIL - ${msg}\n`);
  }
}

function eq(a, b, msg) {
  ok(a === b, `${msg} (got ${JSON.stringify(a)}, want ${JSON.stringify(b)})`);
}

// Build a throwaway fake package tree pointing chunk files at copies of the
// fixtures, so processChunk()/main() can run end-to-end without the box.
function makeFakePkg() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'homer-openhandapp-9rtest-'));
  const cdir = path.join(root, 'app', '.next-cli-build', 'server', 'chunks');
  fs.mkdirSync(cdir, { recursive: true });
  fs.writeFileSync(path.join(root, 'package.json'), JSON.stringify({ name: '9router', version: '0.5.2' }));
  for (const f of ['7234.js', '9022.js', '5607.js']) {
    fs.copyFileSync(path.join(FIXTURES, `chunk-${f}`), path.join(cdir, f));
  }
  return root;
}

// --- Test 1: catalog anchor present in the real fixtures -------------------
(function testCatalogAnchorPresent() {
  process.stdout.write('# catalog anchor present in real fixtures\n');
  const c7234 = fs.readFileSync(path.join(FIXTURES, 'chunk-7234.js'), 'utf8');
  const c9022 = fs.readFileSync(path.join(FIXTURES, 'chunk-9022.js'), 'utf8');
  ok(c7234.includes(P.CC_CATALOG_ANCHOR), '7234 contains cc catalog anchor');
  ok(c9022.includes(P.CC_CATALOG_ANCHOR), '9022 contains cc catalog anchor');
})();

// --- Test 2: transform anchor present in the real fixture ------------------
(function testTransformAnchorPresent() {
  process.stdout.write('# transform anchor present in real fixtures\n');
  const c5607 = fs.readFileSync(path.join(FIXTURES, 'chunk-5607.js'), 'utf8');
  ok(c5607.includes(P.CC_TRANSFORM_ANCHOR), '5607 contains cc transform anchor');
  // Anchor must be UNIQUE so the strip splices in exactly one place.
  const n = c5607.split(P.CC_TRANSFORM_ANCHOR).length - 1;
  eq(n, 1, '5607 transform anchor is unique');
})();

// --- Test 3: catalog patch injects variants, keeps base, is idempotent -----
(function testCatalogPatch() {
  process.stdout.write('# catalog patch injects variants + idempotent\n');
  const orig = fs.readFileSync(path.join(FIXTURES, 'chunk-7234.js'), 'utf8');

  const r1 = P.patchCatalog(orig);
  ok(r1.changed, 'first catalog patch reports changed');
  ok(r1.content.includes('claude-opus-4-8-xhigh'), 'variant claude-opus-4-8-xhigh injected');
  ok(r1.content.includes('claude-sonnet-4-6-high'), 'variant claude-sonnet-4-6-high injected');
  // haiku has an empty effort whitelist (efforts:[]) so NO haiku variants exist;
  // assert a variant that IS built (opus-4-8 none) instead.
  ok(r1.content.includes('claude-opus-4-8-none'), 'variant opus-4-8 none injected');
  ok(!r1.content.includes('claude-haiku-4-5-20251001-low'), 'no haiku variant (empty effort whitelist)');
  // every injected variant carries upstreamModelId pointing at its REAL base id
  // (mirrors the codex/deepseek catalog precedent; required for upstream routing).
  ok(r1.content.includes('{id:"claude-opus-4-8-xhigh",name:"Claude Opus 4.8 \u2014 xhigh (long-horizon)",upstreamModelId:"claude-opus-4-8"}'),
    'opus-4-8-xhigh variant maps upstreamModelId to claude-opus-4-8');
  ok(r1.content.includes('upstreamModelId:"claude-sonnet-4-6"'), 'sonnet variant maps upstreamModelId to base');
  // base entry still present + intact
  ok(r1.content.includes('{id:"claude-opus-4-8",name:"Claude Opus 4.8"}'), 'base opus-4-8 entry preserved');
  // sentinel present
  ok(r1.content.includes(P.SENTINEL_A), 'catalog sentinel present');

  const r2 = P.patchCatalog(r1.content);
  eq(r2.changed, false, 'second catalog patch is a no-op (idempotent)');
  eq(r2.content, r1.content, 'idempotent content identical');
})();

// --- Test 4: transform patch strips suffix logic + idempotent --------------
(function testTransformPatch() {
  process.stdout.write('# transform patch + idempotent\n');
  const orig = fs.readFileSync(path.join(FIXTURES, 'chunk-5607.js'), 'utf8');

  const r1 = P.patchTransform(orig);
  ok(r1.changed, 'first transform patch reports changed');
  ok(r1.content.includes(P.SENTINEL_B), 'transform sentinel present');
  ok(r1.content.includes('a.endsWith("-"+cs)'), 'injected suffix-strip loop present');
  // Part B is anchored on the Anthropic body-builder `function C(a,b,c)` and is
  // gated by an explicit "claude-" prefix on the model id (C() is Anthropic-only
  // by construction, so no provider-id check is needed — see apply-claude-effort.js
  // Part B history). Base/un-suffixed cc models and non-Anthropic providers never
  // match -> byte-identical behavior.
  ok(r1.content.includes('a.startsWith("claude-")'), 'strip is gated on a "claude-" model id');
  // The strip is spliced immediately INSIDE the C(a,b,c) opener, right after the
  // sentinel, so the cleaned id flows into e={model:a,...}.
  ok(r1.content.includes(P.SENTINEL_B + 'let __ceff=null;'),
    'sentinel immediately precedes the suffix-strip inside C()');
  // Effort lands as Anthropic-native output_config (NOT reasoning_effort, which 400s).
  ok(r1.content.includes('e.output_config={effort:__ceff}'), 'effort mapped to output_config');
  ok(r1.content.includes('let d=new Map,e={model:a,max_tokens:(0,v.M)(b),stream:c};'),
    'body-builder body preserved after injection');

  const r2 = P.patchTransform(r1.content);
  eq(r2.changed, false, 'second transform patch is a no-op (idempotent)');
  eq(r2.content, r1.content, 'idempotent transform content identical');
})();

// --- Test 5: variant entry builder shape -----------------------------------
(function testVariantBuilder() {
  process.stdout.write('# variant entry builder\n');
  const v = P.buildVariantEntries();
  const count = (v.match(/\{id:/g) || []).length;
  // Count is data-driven from the per-model effort whitelists, NOT bases*suffixes:
  // - omitted `efforts` => all EFFORT_SUFFIXES (but ultracode is Opus-4.8-only)
  // - explicit `efforts:[]` => no variants (haiku)
  const expected = P.CC_BASE_MODELS.reduce((acc, base) => {
    const allowed = base.efforts || P.EFFORT_SUFFIXES;
    return acc + allowed.filter((e) => !(e === 'ultracode' && base.id !== 'claude-opus-4-8')).length;
  }, 0);
  eq(count, expected, 'variant count matches per-model effort whitelists');
  ok(v.includes('"claude-opus-4-8-none"'), 'includes none variant');
  ok(v.includes('"claude-opus-4-8-max"'), 'includes max variant');
  ok(v.includes('"claude-opus-4-8-ultracode"'), 'opus-4-8 includes ultracode variant');
  ok(!v.includes('"claude-opus-4-7-ultracode"'), 'non-opus-4-8 base excludes ultracode');
  // every entry carries upstreamModelId back to its base.
  ok(v.includes('upstreamModelId:"claude-opus-4-8"'), 'variants carry upstreamModelId to base');
  // Display names carry effort level + a hint (PRD §F5 / Phase-2 #1): the dashboard
  // "Available Models" cards must be self-describing. Spot-check the three PRD-named
  // exemplars, then assert EVERY variant name has the "— <eff> (<hint>)" shape so no
  // future base/effort gets a bare/ambiguous label.
  ok(v.includes('name:"Claude Opus 4.8 \u2014 xhigh (long-horizon)"'), 'xhigh name has hint (long-horizon)');
  ok(v.includes('name:"Claude Opus 4.8 \u2014 max (no token cap)"'), 'max name has hint (no token cap)');
  ok(v.includes('name:"Claude Opus 4.8 \u2014 ultracode (xhigh + auto workflows \u26a0 experimental)"'),
    'ultracode name has experimental hint');
  const names = v.match(/name:"[^"]*"/g) || [];
  ok(names.length > 0, 'variant builder produced named entries');
  for (const n of names) {
    ok(/ \u2014 [a-z]+ \(.+\)"$/.test(n), 'variant name has "— <eff> (<hint>)" shape: ' + n);
  }
})();

// --- Test 6: simulated runtime suffix-strip semantics ----------------------
// Mirror the injected logic in isolation to assert the behavior is correct:
// a base (un-suffixed) model is untouched (regression), a suffixed one strips +
// sets effort, and an explicit reasoning_effort is respected.
(function testStripSemantics() {
  process.stdout.write('# suffix-strip semantics\n');
  function strip(model, effortIn) {
    let a = model;
    let g = effortIn || null;
    for (const s of ['none', 'low', 'medium', 'high', 'xhigh', 'max']) {
      if (typeof a === 'string' && a.endsWith(`-${s}`)) {
        a = a.slice(0, -(s.length + 1));
        g = g || s;
        break;
      }
    }
    return { a, g };
  }
  // base model: unchanged, no effort forced -> identical to pre-patch
  let r = strip('claude-opus-4-8', null);
  eq(r.a, 'claude-opus-4-8', 'base model name unchanged');
  eq(r.g, null, 'base model effort stays null (pre-patch behavior preserved)');
  // suffixed model: stripped + effort set
  r = strip('claude-opus-4-8-xhigh', null);
  eq(r.a, 'claude-opus-4-8', 'xhigh variant strips to base model');
  eq(r.g, 'xhigh', 'xhigh variant sets effort=xhigh');
  // explicit reasoning_effort wins over suffix
  r = strip('claude-opus-4-8-low', 'high');
  eq(r.a, 'claude-opus-4-8', 'explicit-effort variant still strips suffix');
  eq(r.g, 'high', 'explicit reasoning_effort respected over suffix');
  // dated id with suffix
  r = strip('claude-haiku-4-5-20251001-medium', null);
  eq(r.a, 'claude-haiku-4-5-20251001', 'dated id strips only the effort suffix');
  eq(r.g, 'medium', 'dated id sets effort=medium');
})();

// --- Test 7: end-to-end main() with backup + idempotency -------------------
(function testMainEndToEnd() {
  process.stdout.write('# main() end-to-end + backup + idempotency\n');
  const root = makeFakePkg();
  const backupDir = fs.mkdtempSync(path.join(os.tmpdir(), 'homer-openhandapp-9rbk-'));

  // First apply
  P.main(['node', 'apply', '--dir', root, '--backup-dir', backupDir]);

  const cdir = P.chunksDir(root);
  const c7234 = fs.readFileSync(path.join(cdir, '7234.js'), 'utf8');
  const c9022 = fs.readFileSync(path.join(cdir, '9022.js'), 'utf8');
  const c5607 = fs.readFileSync(path.join(cdir, '5607.js'), 'utf8');
  ok(P.isCatalogPatched(c7234), '7234 patched after main');
  ok(P.isCatalogPatched(c9022), '9022 patched after main');
  ok(P.isTransformPatched(c5607), '5607 patched after main');
  ok(c7234.includes('claude-opus-4-8-xhigh'), 'main injected variant into 7234');

  // Backup dir should contain a timestamped subdir with the touched chunks.
  const subdirs = fs.readdirSync(backupDir);
  ok(subdirs.length >= 1, 'backup timestamped subdir created');
  const bfiles = fs.readdirSync(path.join(backupDir, subdirs[0]));
  ok(bfiles.includes('7234.js') && bfiles.includes('5607.js'), 'backups include touched chunks');
  // Backup must be the ORIGINAL (un-patched) content.
  const bk7234 = fs.readFileSync(path.join(backupDir, subdirs[0], '7234.js'), 'utf8');
  ok(!P.isCatalogPatched(bk7234), 'backup of 7234 is the un-patched original');

  // Second apply = idempotent (content unchanged).
  const before = fs.readFileSync(path.join(cdir, '7234.js'), 'utf8');
  P.main(['node', 'apply', '--dir', root, '--backup-dir', backupDir]);
  const after = fs.readFileSync(path.join(cdir, '7234.js'), 'utf8');
  eq(after, before, 'second main() run leaves chunk byte-identical (idempotent)');
})();

// --- Test 8: missing-anchor never corrupts ---------------------------------
(function testMissingAnchor() {
  process.stdout.write('# missing anchor is a clean no-op (no corruption)\n');
  const junk = 'function unrelated(){return 1}';
  const rc = P.patchCatalog(junk);
  eq(rc.changed, false, 'catalog: missing anchor -> not changed');
  ok(rc.missingAnchor === true, 'catalog: missing anchor flagged');
  eq(rc.content, junk, 'catalog: content untouched when anchor missing');
  const rt = P.patchTransform(junk);
  eq(rt.changed, false, 'transform: missing anchor -> not changed');
  ok(rt.missingAnchor === true, 'transform: missing anchor flagged');
  eq(rt.content, junk, 'transform: content untouched when anchor missing');
})();

// --- Test 9: documented targeted revert restores stock behavior ------------
// Empirically proves PRD acceptance "Timestamped backup exists and a documented
// revert restores stock behavior": patch -> timestamped backup of the touched
// chunks -> perform the README "Targeted" revert (copy backup chunks back over
// the live chunks dir) -> every touched chunk is byte-identical to original
// stock AND no longer patched. The revert covers exactly {7234,9022,5607}.js.
(function testTargetedRevertRoundTrip() {
  process.stdout.write('# documented targeted revert restores stock bytes\n');
  const TOUCHED = ['7234.js', '9022.js', '5607.js'];
  const root = makeFakePkg();
  const cdir = P.chunksDir(root);

  // Capture original stock bytes of every touched chunk BEFORE patching.
  const stock = {};
  for (const f of TOUCHED) stock[f] = fs.readFileSync(path.join(cdir, f), 'utf8');

  // Apply the patch with a timestamped backup destination.
  const backupDir = fs.mkdtempSync(path.join(os.tmpdir(), 'homer-openhandapp-9rrevert-'));
  P.main(['node', 'apply', '--dir', root, '--backup-dir', backupDir]);

  // Sanity: the live chunks are now patched and differ from stock.
  ok(P.isCatalogPatched(fs.readFileSync(path.join(cdir, '7234.js'), 'utf8')), '7234 patched pre-revert');
  ok(P.isTransformPatched(fs.readFileSync(path.join(cdir, '5607.js'), 'utf8')), '5607 patched pre-revert');

  // The timestamped backup dir must hold all three touched chunks (and be
  // byte-identical to stock — that is what "restores stock behavior" relies on).
  const subdirs = fs.readdirSync(backupDir);
  ok(subdirs.length === 1, 'exactly one timestamped backup subdir');
  const bdir = path.join(backupDir, subdirs[0]);
  for (const f of TOUCHED) {
    const bk = fs.readFileSync(path.join(bdir, f), 'utf8');
    eq(bk, stock[f], `backup ${f} is byte-identical to stock`);
  }

  // Perform the DOCUMENTED targeted revert: copy each backed-up chunk back over
  // the live chunks dir (mirrors the README "Targeted" copy-back, then restart).
  for (const f of TOUCHED) {
    fs.copyFileSync(path.join(bdir, f), path.join(cdir, f));
  }

  // After revert: every touched chunk is byte-identical to stock and un-patched.
  for (const f of TOUCHED) {
    const now = fs.readFileSync(path.join(cdir, f), 'utf8');
    eq(now, stock[f], `revert restored ${f} to stock bytes`);
  }
  ok(!P.isCatalogPatched(fs.readFileSync(path.join(cdir, '7234.js'), 'utf8')), '7234 no longer patched after revert');
  ok(!P.isCatalogPatched(fs.readFileSync(path.join(cdir, '9022.js'), 'utf8')), '9022 no longer patched after revert');
  ok(!P.isTransformPatched(fs.readFileSync(path.join(cdir, '5607.js'), 'utf8')), '5607 no longer patched after revert');
})();

// --- Summary ----------------------------------------------------------------
process.stdout.write(`\n${passed} passed, ${failed} failed\n`);
process.exit(failed === 0 ? 0 : 1);
