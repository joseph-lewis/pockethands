#!/usr/bin/env node
/*
 * patch.test.js — unit tests for apply-claude-effort.js against the REAL committed
 * 9Router fixtures (pockethands/9router-patches/fixtures/chunk-*.js).
 *
 * Zero dependencies — a tiny assert harness so it runs with plain `node`.
 *
 * Coverage (PRD test-plan §1, static):
 *   - anchors found in the real fixtures (catalog in 7234 & 9022, transform in 6379)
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
  for (const f of ['7234.js', '9022.js', '6379.js']) {
    fs.copyFileSync(path.join(FIXTURES, `chunk-${f}`), path.join(cdir, f));
  }
  // CLIENT (browser) bundle — the dashboard "Available Models" cards render from a
  // SEPARATE content-hashed client chunk under static/chunks/. Mirror that here in a
  // NESTED subdir with a hashed filename so collectJsFiles()/findClientCatalogChunks()
  // must recurse + glob (not hardcode) to find it, exactly like production.
  const clientDir = path.join(root, 'app', '.next-cli-build', 'static', 'chunks');
  fs.mkdirSync(clientDir, { recursive: true });
  fs.copyFileSync(
    path.join(FIXTURES, 'chunk-client-505.js'),
    path.join(clientDir, '505-189215c1255c77e3.js')
  );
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

// --- Test 2: transform anchors present in the real fixture -----------------
(function testTransformAnchorPresent() {
  process.stdout.write('# transform anchors present in real fixtures\n');
  // Part B lives in the request-dispatch handler 6379.js (logs `[MODALITY]
  // stripped unsupported media for ${Y}/${Z}`) — the REAL upstream model emit
  // site. (Prior anchors in 5607.js/8202.js were empirically falsified by a live
  // 404 — the cc/Claude OAuth path did not flow its model through them.)
  const c6379 = fs.readFileSync(path.join(FIXTURES, 'chunk-6379.js'), 'utf8');
  ok(c6379.includes(P.CC_TRANSFORM_ANCHOR), '6379 contains cc model-destructure anchor');
  ok(c6379.includes(P.CC_THINKING_ANCHOR), '6379 contains cc upstream-model-resolve anchor');
  // Both anchors must be UNIQUE so each splice lands in exactly one place.
  eq(c6379.split(P.CC_TRANSFORM_ANCHOR).length - 1, 1, '6379 destructure anchor is unique');
  eq(c6379.split(P.CC_THINKING_ANCHOR).length - 1, 1, '6379 model-resolve anchor is unique');
})();

// --- Test 3: catalog patch injects variants, keeps base, is idempotent -----
(function testCatalogPatch() {
  process.stdout.write('# catalog patch injects variants + idempotent\n');
  const orig = fs.readFileSync(path.join(FIXTURES, 'chunk-7234.js'), 'utf8');

  const r1 = P.patchCatalog(orig);
  ok(r1.changed, 'first catalog patch reports changed');
  ok(r1.content.includes('claude-opus-4-8-xhigh'), 'variant claude-opus-4-8-xhigh injected');
  ok(r1.content.includes('claude-sonnet-4-6-high'), 'variant claude-sonnet-4-6-high injected');
  ok(r1.content.includes('claude-opus-4-8-none'), 'variant opus-4-8 none injected');
  // ALL base models (incl haiku) get the full effort suffix set (product decision
  // 2026-06-22: expose all 6 levels per model, no per-model whitelist).
  ok(r1.content.includes('claude-haiku-4-5-20251001-xhigh'), 'haiku DOES get effort variants');
  // ultracode is opus-4.8 only.
  ok(r1.content.includes('claude-opus-4-8-ultracode'), 'opus-4-8 ultracode variant injected');
  ok(!r1.content.includes('claude-opus-4-7-ultracode'), 'non-opus-4-8 base has no ultracode');
  // base entry still present + intact (suffix-strip happens at the dispatch layer,
  // so variant catalog ids do NOT carry an upstreamModelId field).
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
  const orig = fs.readFileSync(path.join(FIXTURES, 'chunk-6379.js'), 'utf8');

  const r1 = P.patchTransform(orig);
  ok(r1.changed, 'first transform patch reports changed');
  ok(r1.content.includes(P.SENTINEL_B), 'transform sentinel present');
  // Splice 1: strip the effort suffix off the model id `Z` (the user-facing id),
  // capturing it in `__ceff`. Gated on a "claude-" prefix so base/un-suffixed cc
  // models AND every non-Claude provider are byte-identical no-ops.
  ok(r1.content.includes('Z.endsWith("-"+cs)'), 'injected suffix-strip loop present (on Z)');
  ok(r1.content.includes('Z.startsWith("claude-")'), 'strip is gated on a "claude-" model id');
  ok(r1.content.includes(P.SENTINEL_B + ',__cult=false,__ceff=(()=>'),
    'sentinel immediately precedes the ultracode flag + suffix-strip after the destructure');
  ok(r1.content.includes('Z.endsWith("-ultracode")'), 'ultracode alias handled in the strip');
  // Splice 2: set the Anthropic-native thinking block (budget format) on body `a`
  // after the upstream model is resolved. NOT reasoning_effort (the cc/OAuth path
  // 400s with "Extra inputs are not permitted") — empirically verified live.
  ok(r1.content.includes('a={...a,thinking:{type:"enabled",budget_tokens:__cb}}'),
    'effort mapped to Anthropic-native thinking budget block on body a');
  ok(r1.content.includes('ae=(0,m.kt)(ab,Z);if(typeof __ceff'),
    'thinking splice lands right after upstream model resolution');

  const r2 = P.patchTransform(r1.content);
  eq(r2.changed, false, 'second transform patch is a no-op (idempotent)');
  eq(r2.content, r1.content, 'idempotent transform content identical');
})();

// --- Test 4b: B3 thinking-injection RUNTIME guards --------------------------
// The 2026-06-23 "-xhigh collapses 2 turns into tool use" fix added two runtime
// guards to Splice 2 (operating on the OpenAI-format request body `a`):
//   (R1) budget_tokens MUST stay < max_tokens (else Anthropic stalls), so when
//        max_tokens is missing/too-small we RAISE max_tokens to budget+8192.
//   (R2) when the history already contains a tool-use loop (an assistant msg with
//        tool_calls, or a role:"tool" msg), thinking is NOT enabled — the
//        OpenAI->Claude conversion can't preserve the required thinking-block
//        signatures, so we fall back to plain pass-through (verified-working).
// We can't run the whole minified handler, so we evaluate JUST the injected
// snippet as a function over (a, __ceff, __cult) and assert the resulting `a`.
(function testThinkingRuntimeGuards() {
  process.stdout.write('# B3 thinking-injection runtime guards\n');
  const patched = P.patchTransform(
    fs.readFileSync(path.join(FIXTURES, 'chunk-6379.js'), 'utf8')
  ).content;
  // Extract the injected snippet: everything the patch added right after the
  // thinking anchor, up to (but not including) the stock continuation `if(R?.mode`.
  const start = patched.indexOf(P.CC_THINKING_ANCHOR) + P.CC_THINKING_ANCHOR.length;
  const end = patched.indexOf('if(R?.mode', start);
  ok(start > P.CC_THINKING_ANCHOR.length && end > start, 'located injected thinking snippet');
  const snippet = patched.slice(start, end);
  // Sanity: the new guards are textually present.
  ok(snippet.includes('__m.role==="tool"'), 'R2: tool-role guard present in snippet');
  ok(snippet.includes('tool_calls'), 'R2: assistant tool_calls guard present in snippet');
  ok(snippet.includes('a.max_tokens||a.max_completion_tokens'), 'R1: reads max_tokens/max_completion_tokens');
  ok(snippet.includes('__cb+8192'), 'R1: raises max_tokens to budget + answer headroom');
  // R2 must be NARROW: it inspects only the LAST non-system message, not the whole
  // history (else thinking is permanently disabled after the first tool use).
  ok(!snippet.includes('.some('), 'R2: does NOT use .some() over whole history (narrow check)');

  // Build a runner that mimics the handler's locals (a, __ceff, __cult) and runs
  // the snippet, returning the mutated `a`.
  const run = (a, __ceff, __cult) => {
    // eslint-disable-next-line no-new-func
    const fn = new Function('a', '__ceff', '__cult', snippet + '\nreturn a;');
    return fn(a, __ceff, __cult);
  };

  // Case 1: first turn (no tool loop), max_tokens absent → thinking enabled,
  // budget=xhigh(32768), max_tokens raised to 32768+8192.
  let a = run({ messages: [{ role: 'user', content: 'hi' }] }, 'xhigh', false);
  ok(a.thinking && a.thinking.budget_tokens === 32768, 'C1: xhigh thinking enabled (budget 32768)');
  ok(a.max_tokens === 32768 + 8192, 'C1: max_tokens raised to budget+8192');
  ok(a.max_tokens > a.thinking.budget_tokens, 'C1: budget < max_tokens (R1 satisfied)');

  // Case 2: first turn but client sent a small max_tokens (4096) → still raised.
  a = run({ max_tokens: 4096, messages: [{ role: 'user', content: 'hi' }] }, 'xhigh', false);
  ok(a.thinking.budget_tokens === 32768 && a.max_tokens === 40960, 'C2: small max_tokens bumped above budget');

  // Case 3: client sent a generous max_tokens (64000) → leave it untouched.
  a = run({ max_tokens: 64000, messages: [{ role: 'user', content: 'hi' }] }, 'high', false);
  ok(a.thinking.budget_tokens === 24576 && a.max_tokens === 64000, 'C3: ample max_tokens left as-is');

  // Case 4 (THE STALL): conversation is mid-tool-loop — last msg is a tool RESULT
  // being fed back (assistant turn still in flight) → thinking NOT enabled.
  a = run({
    max_tokens: 8192,
    messages: [
      { role: 'user', content: 'do work' },
      { role: 'assistant', tool_calls: [{ id: 't1', function: { name: 'read' } }] },
      { role: 'tool', tool_call_id: 't1', content: 'file contents' },
    ],
  }, 'xhigh', false);
  ok(!a.thinking, 'C4: mid-tool-loop (last msg = tool result) → thinking NOT enabled (no stall)');
  ok(a.max_tokens === 8192, 'C4: max_tokens untouched when thinking is skipped');

  // Case 4b (THE NARROWING FIX): a COMPLETED tool turn followed by a fresh user
  // message is a NEW turn → thinking SHOULD be enabled (Sentinel medium finding:
  // the old whole-history .some() wrongly disabled thinking here forever).
  a = run({
    messages: [
      { role: 'user', content: 'do work' },
      { role: 'assistant', tool_calls: [{ id: 't1', function: { name: 'read' } }] },
      { role: 'tool', tool_call_id: 't1', content: 'file contents' },
      { role: 'assistant', content: 'Done. Here is the summary.' },
      { role: 'user', content: 'now do something else' },
    ],
  }, 'xhigh', false);
  ok(a.thinking && a.thinking.budget_tokens === 32768,
    'C4b: completed tool turn + fresh user msg → thinking ENABLED (narrow guard)');

  // Case 4c: last assistant message is still holding tool_calls (awaiting results)
  // → mid-loop → thinking skipped.
  a = run({
    messages: [
      { role: 'user', content: 'x' },
      { role: 'assistant', tool_calls: [{ id: 't1' }] },
    ],
  }, 'xhigh', false);
  ok(!a.thinking, 'C4c: last msg = assistant with pending tool_calls → thinking skipped');

  // Case 4d: trailing system message after a tool result must NOT mask the mid-loop
  // state — the guard skips system msgs and still sees the tool result as last.
  a = run({
    messages: [
      { role: 'user', content: 'x' },
      { role: 'assistant', tool_calls: [{ id: 't1' }] },
      { role: 'tool', tool_call_id: 't1', content: 'r' },
      { role: 'system', content: 'reminder' },
    ],
  }, 'xhigh', false);
  ok(!a.thinking, 'C4d: trailing system msg ignored; mid-tool-loop still detected');

  // Case 5: plain first-turn conversation with no tools at all → thinking enabled.
  a = run({
    messages: [{ role: 'user', content: 'just a question' }],
  }, 'max', false);
  ok(a.thinking && a.thinking.budget_tokens === 128000, 'C5: no tools in history → thinking enabled (max)');

  // Case 6: non-Claude provider (__ceff null) → complete no-op.
  a = run({ max_tokens: 100, messages: [{ role: 'user', content: 'x' }] }, null, false);
  ok(!a.thinking && a.max_tokens === 100, 'C6: __ceff null → body untouched');

  // Case 7: ultracode still injects its system message even mid-tool-loop
  // (workflow permission is independent of thinking), but does NOT enable thinking.
  a = run({
    messages: [
      { role: 'user', content: 'x' },
      { role: 'assistant', tool_calls: [{ id: 't1' }] },
    ],
  }, 'xhigh', true);
  ok(!a.thinking, 'C7: ultracode mid-tool-loop → thinking still skipped (R2)');
  ok(a.messages[0].role === 'system' && /ultracode mode/.test(a.messages[0].content),
    'C7: ultracode system message still prepended');

  // Case 8: explicit inbound thinking is never clobbered.
  a = run({ thinking: { type: 'enabled', budget_tokens: 5 }, messages: [{ role: 'user', content: 'x' }] }, 'xhigh', false);
  ok(a.thinking.budget_tokens === 5, 'C8: pre-existing inbound thinking preserved');
})();

// --- Test 5: variant entry builder shape -----------------------------------
(function testVariantBuilder() {
  process.stdout.write('# variant entry builder\n');
  const v = P.buildVariantEntries();
  const count = (v.match(/\{id:/g) || []).length;
  // Count = (every base model × every effort suffix) + 1 ultracode (opus-4.8 only).
  const expected = P.CC_BASE_MODELS.length * P.EFFORT_SUFFIXES.length + 1;
  eq(count, expected, 'variant count = bases*suffixes + ultracode');
  ok(v.includes('"claude-opus-4-8-none"'), 'includes none variant');
  ok(v.includes('"claude-opus-4-8-max"'), 'includes max variant');
  ok(v.includes('"claude-opus-4-8-ultracode"'), 'opus-4-8 includes ultracode variant');
  ok(!v.includes('"claude-opus-4-7-ultracode"'), 'non-opus-4-8 base excludes ultracode');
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
  const c6379 = fs.readFileSync(path.join(cdir, '6379.js'), 'utf8');
  ok(P.isCatalogPatched(c7234), '7234 patched after main');
  ok(P.isCatalogPatched(c9022), '9022 patched after main');
  ok(P.isTransformPatched(c6379), '6379 patched after main');
  ok(c7234.includes('claude-opus-4-8-xhigh'), 'main injected variant into 7234');

  // CLIENT UI: main() must ALSO patch the content-hashed client bundle so the
  // dashboard "Available Models" cards render the variants (not just the API).
  const clientChunk = path.join(root, 'app', '.next-cli-build', 'static', 'chunks', '505-189215c1255c77e3.js');
  const cClient = fs.readFileSync(clientChunk, 'utf8');
  ok(P.isCatalogPatched(cClient), 'client bundle patched after main (dashboard cards)');
  ok(cClient.includes('claude-opus-4-8-xhigh'), 'main injected variant into client bundle');
  ok(cClient.includes('claude-opus-4-8-ultracode'), 'main injected ultracode into client bundle');

  // Backup dir should contain a timestamped subdir with the touched chunks.
  const subdirs = fs.readdirSync(backupDir);
  ok(subdirs.length >= 1, 'backup timestamped subdir created');
  const bfiles = fs.readdirSync(path.join(backupDir, subdirs[0]));
  ok(bfiles.includes('7234.js') && bfiles.includes('6379.js'), 'backups include touched chunks');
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
// stock AND no longer patched. The revert covers exactly {7234,9022,6379}.js.
(function testTargetedRevertRoundTrip() {
  process.stdout.write('# documented targeted revert restores stock bytes\n');
  const TOUCHED = ['7234.js', '9022.js', '6379.js'];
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
  ok(P.isTransformPatched(fs.readFileSync(path.join(cdir, '6379.js'), 'utf8')), '6379 patched pre-revert');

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
  ok(!P.isTransformPatched(fs.readFileSync(path.join(cdir, '6379.js'), 'utf8')), '6379 no longer patched after revert');
})();

// --- Test 10: client-UI catalog discovery + patch (dashboard cards) ---------
// The dashboard "Available Models" card renders from a SEPARATE client bundle
// (webpack module 12090 / PROVIDER_MODELS) under static/chunks/ — NOT the server
// chunks. Without patching it, variants list via /api/models + /v1/models but never
// SHOW as cards. This test proves the glob-based discovery finds the content-hashed
// client chunk, patches it with the SAME catalog injection, and is idempotent.
(function testClientUiCatalogPatch() {
  process.stdout.write('# client-UI catalog discovery + patch (dashboard cards)\n');
  const root = makeFakePkg();

  // The committed client fixture carries the cc catalog anchor (it is the cc
  // provider catalog region lifted from the real client bundle).
  const cf = fs.readFileSync(path.join(FIXTURES, 'chunk-client-505.js'), 'utf8');
  ok(cf.includes(P.CC_CATALOG_ANCHOR), 'client fixture contains cc catalog anchor');

  // Discovery must recurse into static/chunks/ and find the hashed client chunk.
  const hits = P.findClientCatalogChunks(root);
  eq(hits.length, 1, 'findClientCatalogChunks locates exactly one client chunk');
  ok(hits[0].endsWith('505-189215c1255c77e3.js'), 'discovery returns the content-hashed client chunk');
  ok(hits[0].includes(path.join('static', 'chunks')), 'discovered chunk is under static/chunks');

  // Patch the whole package and assert the client chunk now carries variants.
  const backupDir = fs.mkdtempSync(path.join(os.tmpdir(), 'homer-openhandapp-9rclient-'));
  P.main(['node', 'apply', '--dir', root, '--backup-dir', backupDir]);

  const patched = fs.readFileSync(hits[0], 'utf8');
  ok(P.isCatalogPatched(patched), 'client chunk carries SENTINEL_A after main');
  ok(patched.includes('claude-opus-4-8-xhigh'), 'client chunk lists xhigh variant');
  ok(patched.includes('claude-haiku-4-5-20251001-max'), 'client chunk lists haiku max variant');
  ok(patched.includes('claude-opus-4-8-ultracode'), 'client chunk lists ultracode variant');
  // base entry preserved (cards for base models must still render).
  ok(patched.includes('{id:"claude-opus-4-8",name:"Claude Opus 4.8"}'), 'client base opus-4-8 entry preserved');

  // The client chunk should have been backed up too (it was touched).
  const subdirs = fs.readdirSync(backupDir);
  ok(subdirs.length >= 1, 'client patch produced a backup subdir');
  const bfiles = fs.readdirSync(path.join(backupDir, subdirs[0]));
  ok(bfiles.includes('505-189215c1255c77e3.js'), 'backup includes the client chunk');

  // Idempotency: a second run leaves the client chunk byte-identical.
  const before = fs.readFileSync(hits[0], 'utf8');
  P.main(['node', 'apply', '--dir', root, '--backup-dir', backupDir]);
  const after = fs.readFileSync(hits[0], 'utf8');
  eq(after, before, 'second main() leaves client chunk byte-identical (idempotent)');

  // --verify must now require client-ui patched too: full verify exits 0.
  // (Run in-process by checking the three sentinels the verify path checks.)
  ok(P.isCatalogPatched(after), 'verify: client-ui catalog patched');
})();

// --- Summary ----------------------------------------------------------------
process.stdout.write(`\n${passed} passed, ${failed} failed\n`);
process.exit(failed === 0 ? 0 : 1);
