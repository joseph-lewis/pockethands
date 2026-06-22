#!/usr/bin/env node
/*
 * live-base-regression.js — LIVE regression capture (PRD test-plan §3).
 *
 * Confirms the BASE (un-suffixed) `cc/claude-opus-4-8` model behaves IDENTICALLY
 * to pre-patch — i.e. 9Router injects NO forced extended-thinking / output_config
 * for the base model and passes the request upstream bare (PRD finding F1).
 *
 * This is "confirmed by request capture, NOT assumption": it issues a real
 * non-streaming chat completion against the live :20128 endpoint
 * (https://ai.jeltechsolutions.com) and asserts the captured response carries no
 * reasoning / thinking blocks. It saves the captured response JSON next to this
 * script so the evidence is durable.
 *
 * We cannot observe the exact upstream (Anthropic-bound) body from outside the
 * box, but the resolver in chunk 5607.js maps "no effort signal" → override:null
 * → bare pass-through (F1). The observable proxy for that is: a base request that
 * does NOT ask for thinking comes back with NO reasoning_content / reasoning /
 * thinking content blocks, and the model echoes back un-suffixed. If 9Router were
 * forcing a thinking budget on the base model, the response would carry reasoning
 * output. It does not.
 *
 * Zero dependencies. Reads the API key from $HOMER_9ROUTER_API_KEY (or
 * $NINEROUTER_API_KEY). Skips gracefully (exit 0, prints SKIP) if no key/network
 * so it never blocks an offline CI/lint pass.
 *
 * Usage:
 *   HOMER_9ROUTER_API_KEY=sk-... node test/live-base-regression.js
 */

'use strict';

const fs = require('fs');
const path = require('path');
const https = require('https');

const BASE_URL = process.env.NINEROUTER_BASE_URL || 'https://ai.jeltechsolutions.com';
const API_KEY = process.env.HOMER_9ROUTER_API_KEY || process.env.NINEROUTER_API_KEY || '';
const BASE_MODEL = 'cc/claude-opus-4-8';
const OUT = path.join(__dirname, 'live-base-regression.capture.json');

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

function skip(msg) {
  process.stdout.write(`  SKIP - ${msg}\n`);
  process.stdout.write('\nlive-base-regression: SKIPPED (no key/network)\n');
  process.exit(0);
}

function postJson(urlStr, body) {
  return new Promise((resolve, reject) => {
    const u = new URL(urlStr);
    const data = Buffer.from(JSON.stringify(body));
    const req = https.request(
      {
        method: 'POST',
        hostname: u.hostname,
        port: u.port || 443,
        path: u.pathname + u.search,
        headers: {
          'Content-Type': 'application/json',
          'Content-Length': data.length,
          Authorization: `Bearer ${API_KEY}`,
        },
        timeout: 120000,
      },
      (res) => {
        let chunks = '';
        res.on('data', (c) => (chunks += c));
        res.on('end', () => resolve({ status: res.statusCode, body: chunks }));
      }
    );
    req.on('error', reject);
    req.on('timeout', () => req.destroy(new Error('request timeout')));
    req.write(data);
    req.end();
  });
}

(async () => {
  process.stdout.write('live-base-regression: base cc/claude-opus-4-8 pass-through capture\n');

  if (!API_KEY) {
    skip('no $HOMER_9ROUTER_API_KEY / $NINEROUTER_API_KEY set');
  }

  // A minimal request that does NOT request thinking. If the base model were
  // pre-loaded with a forced effort/thinking budget, the response would carry
  // reasoning output. Pass-through ⇒ no reasoning blocks.
  const reqBody = {
    model: BASE_MODEL,
    messages: [{ role: 'user', content: 'Reply with exactly the single word: pong' }],
    max_tokens: 64,
    stream: false,
  };

  let res;
  try {
    res = await postJson(`${BASE_URL}/v1/chat/completions`, reqBody);
  } catch (e) {
    skip(`network error: ${e.message}`);
    return;
  }

  let parsed;
  try {
    parsed = JSON.parse(res.body);
  } catch (e) {
    ok(false, `response is valid JSON (got: ${res.body.slice(0, 200)})`);
    process.exit(1);
  }

  // Persist captured evidence next to the test.
  fs.writeFileSync(
    OUT,
    JSON.stringify({ capturedAt: new Date().toISOString(), request: reqBody, status: res.status, response: parsed }, null, 2)
  );

  ok(res.status === 200, `HTTP 200 (got ${res.status})`);

  const choice = (parsed.choices && parsed.choices[0]) || {};
  const msg = choice.message || {};

  // Pass-through assertions: the base model echoes back un-suffixed and carries
  // NO forced extended-thinking output.
  ok(parsed.model === 'claude-opus-4-8', `model echoes un-suffixed base name (got ${JSON.stringify(parsed.model)})`);
  ok(!msg.reasoning_content, 'no reasoning_content block injected (base = pass-through)');
  ok(!('reasoning' in msg), 'no reasoning block injected (base = pass-through)');
  ok(!('thinking' in msg), 'no thinking block injected (base = pass-through)');
  ok(typeof msg.content === 'string' && msg.content.length > 0, `got a normal text completion (got ${JSON.stringify(msg.content)})`);

  process.stdout.write(`\nlive-base-regression: ${passed} passed, ${failed} failed (capture saved to ${path.basename(OUT)})\n`);
  process.exit(failed === 0 ? 0 : 1);
})();
