// Tests for the `gocode-notify launch` CLI command (cmdLaunch): positional task
// → message, --prd-file → base64 prd_markdown, the mutually-exclusive usage
// guard, the explicit non-zero-exit-on-failure contract (PRD §4.2, unlike the
// always-exit-0 `send`), no offline-outbox queueing, and the --agent-driven step.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { writeCredentials, type Credentials } from "../src/creds.js";
import { listOutbox } from "../src/outbox.js";
import { cmdLaunch } from "../src/cli.js";
import type { StepLine } from "../src/agent.js";

/** Fresh temp HOME pointing PathOpts at it. */
async function tempHome(): Promise<{ home: string }> {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-launch-cmd-"));
  return { home };
}

interface Captured {
  method: string;
  url: string;
  headers: http.IncomingHttpHeaders;
  body: string;
}

/** Start a mock launch server; `handler` decides the response per request. */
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

/** Run `fn` with console.log/error silenced (keeps test output readable). */
async function quiet<T>(fn: () => Promise<T>): Promise<T> {
  const log = console.log;
  const err = console.error;
  console.log = () => {};
  console.error = () => {};
  try {
    return await fn();
  } finally {
    console.log = log;
    console.error = err;
  }
}

function ok202(res: http.ServerResponse): void {
  res.writeHead(202, { "content-type": "application/json" });
  res.end(
    JSON.stringify({
      loop_id: "loop-abc",
      project_id: "ide-launch-1",
      conversation_id: "ide-launch-1",
      prd_title: "Refactor auth",
      origin: "ide-launch",
      deep_link: "gocode://conversation/ide-launch-1",
    }),
  );
}

test("cmdLaunch posts the task as message, exits 0, queues nothing", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => ok202(res));
  t.after(() => srv.close());
  await pair(home, srv.url);

  const code = await quiet(() =>
    cmdLaunch(["Refactor the auth module, add tests", "--repo", "me/app", "--branch", "ra"], {
      ...home,
      env: {},
    }),
  );

  assert.equal(code, 0);
  assert.equal(srv.requests.length, 1);
  const req = srv.requests[0];
  assert.equal(req.method, "POST");
  assert.equal(req.url, "/api/v1/notify/launch");
  assert.equal(req.headers.authorization, "Bearer gck_testkey0000000000000000000000");
  const body = JSON.parse(req.body);
  assert.equal(body.message, "Refactor the auth module, add tests");
  assert.equal(body.selected_repository, "me/app");
  assert.equal(body.branch_suffix, "ra");
  assert.ok(!("prd_markdown" in body));
  // An explicit launch never queues to the offline outbox (PRD §4.2).
  assert.deepEqual(await listOutbox(home), []);
});

test("cmdLaunch reads --prd-file and sends base64 prd_markdown (no message)", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => ok202(res));
  t.after(() => srv.close());
  await pair(home, srv.url);

  const prd = "# My PRD\n\n- [ ] do the thing\n";
  const prdPath = path.join(home.home, "my-prd.md");
  await fs.writeFile(prdPath, prd, "utf8");

  const code = await quiet(() => cmdLaunch(["--prd-file", prdPath], { ...home, env: {} }));
  assert.equal(code, 0);
  const body = JSON.parse(srv.requests[0].body);
  assert.equal(body.prd_markdown, Buffer.from(prd, "utf8").toString("base64"));
  assert.equal(body.prd_filename, "my-prd.md");
  assert.ok(!("message" in body));
});

test("cmdLaunch rejects task AND --prd-file with exit 2 and no request", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => ok202(res));
  t.after(() => srv.close());
  await pair(home, srv.url);

  const code = await quiet(() =>
    cmdLaunch(["build X", "--prd-file", "/tmp/whatever.md"], { ...home, env: {} }),
  );
  assert.equal(code, 2);
  assert.equal(srv.requests.length, 0, "a usage error must not hit the network");
});

test("cmdLaunch rejects neither task nor --prd-file with exit 2 and no request", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => ok202(res));
  t.after(() => srv.close());
  await pair(home, srv.url);

  const code = await quiet(() => cmdLaunch([], { ...home, env: {} }));
  assert.equal(code, 2);
  assert.equal(srv.requests.length, 0);
});

test("cmdLaunch exits non-zero on a server failure (explicit action, not fire-and-forget)", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(403, { "content-type": "application/json" });
    res.end(JSON.stringify({ detail: "ralph:start permission required" }));
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const code = await quiet(() => cmdLaunch(["build X"], { ...home, env: {} }));
  assert.equal(code, 1, "a failed launch reports a real failure with a non-zero exit");
  // Failures are never queued for retry (unlike send).
  assert.deepEqual(await listOutbox(home), []);
});

test("cmdLaunch with no credentials exits non-zero (re-pair hint surfaced)", async () => {
  const home = await tempHome(); // never paired
  const code = await quiet(() => cmdLaunch(["build X"], { ...home, env: {} }));
  assert.equal(code, 1);
});

test("cmdLaunch --agent-driven emits one ok step line", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => ok202(res));
  t.after(() => srv.close());
  await pair(home, srv.url);

  const lines: StepLine[] = [];
  const code = await cmdLaunch(["build me X", "--agent-driven"], {
    ...home,
    env: {},
    sink: (line) => lines.push(line),
  });
  assert.equal(code, 0);
  assert.equal(lines.length, 1);
  assert.equal(lines[0].step, "launch");
  assert.equal(lines[0].ok, true);
  assert.match(lines[0].detail, /loop-abc/);
});
