// Tests for the `gocode-notify mcp` server module (PRD §4.3): the exported
// TOOLS shape (exactly three tools with valid input schemas) and the tool
// handlers — `gocode_notify` (validation + flag→payload mapping + non-blocking
// send), `gocode_notify_status` (paired/unpaired self-diagnosis), and
// `gocode_launch_autopilot` (validation + funnel through the shared launch()).
//
// The full JSON-RPC `initialize` + `tools/list` handshake over a transport is a
// separate tracker task; here we drive the handler functions directly.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { writeCredentials, type Credentials } from "../src/creds.js";
import { NOTIFY_KINDS } from "../src/send.js";
import {
  TOOLS,
  NOTIFY_TOOL,
  STATUS_TOOL,
  LAUNCH_TOOL,
  handleNotify,
  handleStatus,
  handleLaunch,
} from "../src/mcp.js";

async function tempHome(): Promise<{ home: string }> {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-mcp-"));
  return { home };
}

interface Captured {
  method: string;
  url: string;
  body: string;
}

/** Start a mock server answering both the send POST and the health GET probe. */
async function mockServer(
  status: () => number,
): Promise<{ url: string; close: () => Promise<void>; requests: Captured[] }> {
  const requests: Captured[] = [];
  const server = http.createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c) => chunks.push(c as Buffer));
    req.on("end", () => {
      requests.push({
        method: req.method ?? "",
        url: req.url ?? "",
        body: Buffer.concat(chunks).toString("utf8"),
      });
      const code = status();
      if (code >= 200 && code < 300) {
        res.writeHead(code, { "content-type": "application/json" });
        res.end(JSON.stringify({ ok: true, sent: 1 }));
      } else {
        res.writeHead(code);
        res.end("boom");
      }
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

const sendRequests = (reqs: Captured[]): Captured[] =>
  reqs.filter((r) => r.url === "/api/v1/notify/send");

test("TOOLS exposes exactly gocode_notify + gocode_notify_status + gocode_launch_autopilot", () => {
  assert.equal(TOOLS.length, 3);
  const names = TOOLS.map((t) => t.name).sort();
  assert.deepEqual(names, [NOTIFY_TOOL, STATUS_TOOL, LAUNCH_TOOL].sort());
});

test("gocode_notify schema requires title and enumerates the canonical kinds", () => {
  const notify = TOOLS.find((t) => t.name === NOTIFY_TOOL);
  assert.ok(notify);
  const schema = notify.inputSchema as {
    type: string;
    required?: string[];
    additionalProperties?: boolean;
    properties: Record<string, { enum?: unknown[] }>;
  };
  assert.equal(schema.type, "object");
  assert.deepEqual(schema.required, ["title"]);
  assert.equal(schema.additionalProperties, false);
  assert.deepEqual(Object.keys(schema.properties).sort(), ["body", "kind", "project", "title"]);
  assert.deepEqual(schema.properties.kind.enum, [...NOTIFY_KINDS]);
});

test("gocode_notify_status takes no arguments", () => {
  const status = TOOLS.find((t) => t.name === STATUS_TOOL);
  assert.ok(status);
  const schema = status.inputSchema as { type: string; properties: Record<string, unknown> };
  assert.equal(schema.type, "object");
  assert.deepEqual(Object.keys(schema.properties), []);
});

test("gocode_launch_autopilot schema requires task and allows optional repo/branch only", () => {
  const launchTool = TOOLS.find((t) => t.name === LAUNCH_TOOL);
  assert.ok(launchTool);
  const schema = launchTool.inputSchema as {
    type: string;
    required?: string[];
    additionalProperties?: boolean;
    properties: Record<string, unknown>;
  };
  assert.equal(schema.type, "object");
  assert.deepEqual(schema.required, ["task"]);
  assert.equal(schema.additionalProperties, false);
  assert.deepEqual(Object.keys(schema.properties).sort(), ["branch", "repo", "task"]);
});

test("handleNotify rejects a missing title without hitting the network", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => 200);
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleNotify({}, home);
  assert.equal(res.isError, true);
  assert.equal(sendRequests(srv.requests).length, 0);
});

test("handleNotify rejects an invalid kind without hitting the network", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => 200);
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleNotify({ title: "hi", kind: "nope" }, home);
  assert.equal(res.isError, true);
  assert.equal(sendRequests(srv.requests).length, 0);
});

test("handleNotify defaults kind to finished and posts once on success", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => 200);
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleNotify({ title: "Build done" }, home);
  assert.notEqual(res.isError, true);
  const sends = sendRequests(srv.requests);
  assert.equal(sends.length, 1);
  const body = JSON.parse(sends[0].body);
  assert.equal(body.kind, "finished");
  assert.equal(body.title, "Build done");
  assert.equal(body.source, "mcp");
});

test("handleNotify maps body/project and an explicit kind into the payload", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => 200);
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleNotify(
    { title: "Halted", body: "needs input", project: "OpenHandApp", kind: "loop_halted" },
    home,
  );
  assert.notEqual(res.isError, true);
  const body = JSON.parse(sendRequests(srv.requests)[0].body);
  assert.equal(body.kind, "loop_halted");
  assert.equal(body.body, "needs input");
  assert.equal(body.project, "OpenHandApp");
});

test("handleNotify reports an error (but does not throw) when delivery fails", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => 500);
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleNotify({ title: "x" }, home);
  assert.equal(res.isError, true);
  const text = (res.content[0] as { text: string }).text;
  assert.match(text, /Could not send/);
});

test("handleStatus flags an unpaired machine as an error", async () => {
  const home = await tempHome();
  const res = await handleStatus(home);
  assert.equal(res.isError, true);
  const text = (res.content[0] as { text: string }).text;
  assert.match(text, /NOT paired/);
});

test("handleStatus reports ok when paired and the server is reachable", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => 200);
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleStatus(home);
  assert.notEqual(res.isError, true);
  const text = (res.content[0] as { text: string }).text;
  assert.match(text, /paired as github:123/);
  assert.match(text, /reachable/);
});

/**
 * Mock launch server: answers `POST /api/v1/notify/launch` with `code` and the
 * given `body` (a 202 projection on success, or an error detail otherwise).
 */
async function mockLaunchServer(
  code: number,
  body: Record<string, unknown>,
): Promise<{ url: string; close: () => Promise<void>; requests: Captured[] }> {
  const requests: Captured[] = [];
  const server = http.createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c) => chunks.push(c as Buffer));
    req.on("end", () => {
      requests.push({
        method: req.method ?? "",
        url: req.url ?? "",
        body: Buffer.concat(chunks).toString("utf8"),
      });
      res.writeHead(code, { "content-type": "application/json" });
      res.end(JSON.stringify(body));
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

const launchRequests = (reqs: Captured[]): Captured[] =>
  reqs.filter((r) => r.url === "/api/v1/notify/launch");

test("handleLaunch rejects a missing task without hitting the network", async (t) => {
  const home = await tempHome();
  const srv = await mockLaunchServer(202, { loop_id: "loop-1" });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleLaunch({}, home);
  assert.equal(res.isError, true);
  const text = (res.content[0] as { text: string }).text;
  assert.match(text, /`task` is required/);
  assert.equal(launchRequests(srv.requests).length, 0);
});

test("handleLaunch funnels through launch() and relays the loop id + deep link", async (t) => {
  const home = await tempHome();
  const srv = await mockLaunchServer(202, {
    loop_id: "loop-42",
    project_id: "conv-42",
    conversation_id: "conv-42",
    prd_title: "Refactor auth",
    origin: "ide-launch",
    deep_link: "gocode://conversation/conv-42",
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleLaunch(
    { task: "Refactor the auth module", repo: "owner/repo", branch: "remote-autopilot" },
    home,
  );
  assert.notEqual(res.isError, true);
  const text = (res.content[0] as { text: string }).text;
  assert.match(text, /loop-42/);
  assert.match(text, /gocode:\/\/conversation\/conv-42/);
  assert.match(text, /close your laptop/);

  const launches = launchRequests(srv.requests);
  assert.equal(launches.length, 1);
  const body = JSON.parse(launches[0].body);
  assert.equal(body.message, "Refactor the auth module");
  assert.equal(body.selected_repository, "owner/repo");
  assert.equal(body.branch_suffix, "remote-autopilot");
  // origin is server-forced (extra="forbid"); the client must NOT smuggle it.
  assert.equal(body.origin, undefined);
});

test("handleLaunch reports an error (re-pair hint) when the launch fails", async (t) => {
  const home = await tempHome();
  const srv = await mockLaunchServer(503, { detail: "mint_unavailable" });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const res = await handleLaunch({ task: "do a big build" }, home);
  assert.equal(res.isError, true);
  const text = (res.content[0] as { text: string }).text;
  assert.match(text, /Could not launch Autopilot loop/);
  assert.match(text, /gocode-notify login/);
});
