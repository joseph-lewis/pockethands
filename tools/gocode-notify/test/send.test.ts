import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { writeCredentials, type Credentials } from "../src/creds.js";
import {
  send,
  isNotifyKind,
  NOTIFY_KINDS,
  notifyLogPath,
  type SendPayload,
} from "../src/send.js";

/** Fresh temp HOME pointing PathOpts at it. */
async function tempHome(): Promise<{ home: string }> {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-send-"));
  return { home };
}

interface Captured {
  method: string;
  url: string;
  headers: http.IncomingHttpHeaders;
  body: string;
}

/**
 * Start a one-shot mock notify server. `handler` decides the response per
 * request and receives the captured request for assertions.
 */
async function mockServer(
  handler: (req: Captured, res: http.ServerResponse) => void,
): Promise<{ url: string; close: () => Promise<void>; requests: Captured[] }> {
  const requests: Captured[] = [];
  const server = http.createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c) => chunks.push(c as Buffer));
    req.on("end", () => {
      const captured: Captured = {
        method: req.method ?? "",
        url: req.url ?? "",
        headers: req.headers,
        body: Buffer.concat(chunks).toString("utf8"),
      };
      requests.push(captured);
      handler(captured, res);
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  return {
    url: `http://127.0.0.1:${port}`,
    requests,
    close: () => new Promise<void>((resolve) => server.close(() => resolve())),
  };
}

async function pair(home: { home: string }, server: string): Promise<void> {
  const creds: Credentials = {
    api_key: "gck_testkey0000000000000000000000",
    server,
    user_id: "github:123",
    label: "Test — Cursor",
  };
  await writeCredentials(creds, home);
}

test("isNotifyKind accepts all canonical kinds (incl. ralph_waiting/ralph_resumed) and rejects others", () => {
  assert.deepEqual(
    [...NOTIFY_KINDS],
    [
      "finished",
      "error",
      "awaiting_input",
      "loop_completed",
      "loop_halted",
      "ralph_waiting",
      "ralph_resumed",
    ],
  );
  for (const k of NOTIFY_KINDS) assert.ok(isNotifyKind(k));
  // New ralph kinds are valid.
  assert.ok(isNotifyKind("ralph_waiting"));
  assert.ok(isNotifyKind("ralph_resumed"));
  // Unknown / old non-push kinds are rejected.
  assert.equal(isNotifyKind("nope"), false);
  assert.equal(isNotifyKind("ralph_question"), false);
  assert.equal(isNotifyKind(undefined), false);
});

test("send posts the right method/path/headers/body and returns sent count", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ ok: true, sent: 2, fcm_enabled: true }));
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const payload: SendPayload = {
    kind: "finished",
    title: "Done",
    source: "cursor",
    project: "OpenHandApp",
    // omitted optional fields must NOT appear in the body
  };
  const result = await send(payload, home);

  assert.equal(result.ok, true);
  assert.equal(result.status, 200);
  assert.equal(result.sent, 2);

  assert.equal(srv.requests.length, 1);
  const req = srv.requests[0];
  assert.equal(req.method, "POST");
  assert.equal(req.url, "/api/v1/notify/send");
  assert.equal(req.headers.authorization, "Bearer gck_testkey0000000000000000000000");
  assert.match(String(req.headers["content-type"]), /application\/json/);

  const sentBody = JSON.parse(req.body);
  assert.deepEqual(sentBody, {
    kind: "finished",
    title: "Done",
    source: "cursor",
    project: "OpenHandApp",
  });
  assert.ok(!("body" in sentBody), "undefined optional fields must be omitted");
  assert.ok(!("dedupe_key" in sentBody));
});

test("send is non-blocking on 5xx: resolves ok:false and logs the failure", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(500);
    res.end("boom");
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  // 5xx is transient → retried up to maxAttempts. Use a no-op sleep so the
  // backoff doesn't slow the test, and assert all 3 attempts were made.
  const result = await send(
    { kind: "error" },
    { ...home, sleepImpl: async () => {} },
  );
  assert.equal(result.ok, false);
  assert.equal(result.status, 500);
  assert.match(result.error ?? "", /500/);

  // The server should have been hit once per attempt (default 3).
  assert.equal(srv.requests.length, 3, "5xx should be retried to maxAttempts");

  // Every failed attempt is recorded to ~/.gocode/notify.log with its index.
  const log = await fs.readFile(notifyLogPath(home), "utf8");
  assert.match(log, /SEND FAIL \(attempt 1\/3, will retry\): server responded 500 for kind=error/);
  assert.match(log, /SEND FAIL \(attempt 3\/3\): server responded 500 for kind=error/);
});

test("send is non-blocking on a network/timeout error (server never responds)", async (t) => {
  const home = await tempHome();
  // Server accepts the connection but never writes a response → forces a timeout.
  const srv = await mockServer(() => {
    /* intentionally no res.end() */
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  // A timeout is transient → retried. No-op sleep keeps the test fast despite
  // the (default 3) attempts.
  const result = await send(
    { kind: "finished" },
    { ...home, timeoutMs: 100, sleepImpl: async () => {} },
  );
  assert.equal(result.ok, false);
  assert.match(result.error ?? "", /timeout after 100ms/);

  // Each timed-out attempt is logged with its index (the retry trail).
  const log = await fs.readFile(notifyLogPath(home), "utf8");
  assert.match(log, /SEND FAIL \(attempt 1\/3, will retry\): timeout after 100ms/);
  assert.match(log, /SEND FAIL \(attempt 3\/3\): timeout after 100ms/);
});

test("send retries a transient failure and SUCCEEDS on a later attempt", async (t) => {
  const home = await tempHome();
  let hits = 0;
  // Fail (500) on the first two requests, then succeed on the third.
  const srv = await mockServer((_req, res) => {
    hits += 1;
    if (hits < 3) {
      res.writeHead(500);
      res.end("cold start");
      return;
    }
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ ok: true, sent: 4 }));
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const result = await send(
    { kind: "finished" },
    { ...home, sleepImpl: async () => {} },
  );
  assert.equal(result.ok, true, "should recover on the 3rd attempt");
  assert.equal(result.sent, 4);
  assert.equal(srv.requests.length, 3);

  // The recovery is recorded so a "worked on retry" story is visible in the log.
  const log = await fs.readFile(notifyLogPath(home), "utf8");
  assert.match(log, /SEND OK on attempt 3\/3 for kind=finished/);
});

test("send does NOT retry a permanent 4xx (auth/bad-request)", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(401);
    res.end("unauthorized");
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const result = await send(
    { kind: "finished" },
    { ...home, sleepImpl: async () => {} },
  );
  assert.equal(result.ok, false);
  assert.equal(result.status, 401);
  // A 4xx is permanent → exactly ONE request, no retry.
  assert.equal(srv.requests.length, 1, "4xx must not be retried");
});

test("send treats a NaN maxAttempts as the default (never skips the loop / crashes)", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ ok: true, sent: 1 }));
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  // A failed CLI numeric parse can hand us NaN. `Math.max(1, NaN)` is NaN,
  // which would skip the loop entirely and throw on `last!.result`. Guard it.
  const result = await send(
    { kind: "finished" },
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    { ...home, maxAttempts: Number.NaN as unknown as number, sleepImpl: async () => {} },
  );
  assert.equal(result.ok, true, "NaN maxAttempts must fall back to a real attempt");
  assert.equal(srv.requests.length, 1);
});

test("send fails cleanly (ok:false) when no credentials are paired", async () => {
  const home = await tempHome();
  const result = await send({ kind: "finished" }, home);
  assert.equal(result.ok, false);
  assert.match(result.error ?? "", /not paired/);

  const log = await fs.readFile(notifyLogPath(home), "utf8");
  assert.match(log, /not paired/);
});

test("explicit server option overrides the credentials server", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ ok: true, sent: 1 }));
  });
  t.after(() => srv.close());
  // Pair against a bogus server, then override with the live one.
  await pair(home, "https://unused.invalid");

  const result = await send({ kind: "finished" }, { ...home, server: srv.url });
  assert.equal(result.ok, true);
  assert.equal(srv.requests.length, 1);
});
