import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { writeCredentials, type Credentials } from "../src/creds.js";
import {
  launch,
  detectIdeLabel,
  LAUNCH_PATH,
  IDE_LABEL_FALLBACK,
} from "../src/launch.js";
import { notifyLogPath } from "../src/send.js";

/** Fresh temp HOME pointing PathOpts at it. */
async function tempHome(): Promise<{ home: string }> {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-launch-"));
  return { home };
}

interface Captured {
  method: string;
  url: string;
  headers: http.IncomingHttpHeaders;
  body: string;
}

/** Start a one-shot mock launch server; `handler` decides the response. */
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

/** A clean env with all IDE signals stripped, for deterministic detection. */
function bareEnv(): NodeJS.ProcessEnv {
  return {};
}

test("detectIdeLabel classifies Cursor, Claude Code, OpenCode, else fallback", () => {
  assert.equal(detectIdeLabel({ CURSOR_TRACE_ID: "x" }), "cursor");
  assert.equal(detectIdeLabel({ CLAUDECODE: "1" }), "claude_code");
  assert.equal(detectIdeLabel({ CLAUDE_CODE_ENTRYPOINT: "cli" }), "claude_code");
  assert.equal(detectIdeLabel({ OPENCODE_BIN: "/usr/bin/opencode" }), "opencode");
  assert.equal(detectIdeLabel({}), IDE_LABEL_FALLBACK);
  // Empty-valued vars do not count as a signal.
  assert.equal(detectIdeLabel({ CURSOR_TRACE_ID: "" }), IDE_LABEL_FALLBACK);
});

test("launch posts the right method/path/headers/body and returns the 202 projection", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(202, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        loop_id: "loop-abc",
        project_id: "ide-launch-123",
        conversation_id: "ide-launch-123",
        prd_title: "Refactor auth",
        origin: "ide-launch",
        deep_link: "gocode://conversation/ide-launch-123",
      }),
    );
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const result = await launch(
    {
      message: "Refactor the auth module, add tests",
      selectedRepository: "me/app",
      branchSuffix: "remote-autopilot",
      ide: "cursor",
    },
    { ...home },
  );

  assert.equal(result.ok, true);
  assert.equal(result.status, 202);
  assert.equal(result.loop_id, "loop-abc");
  assert.equal(result.project_id, "ide-launch-123");
  assert.equal(result.conversation_id, "ide-launch-123");
  assert.equal(result.prd_title, "Refactor auth");
  assert.equal(result.origin, "ide-launch");
  assert.equal(result.deep_link, "gocode://conversation/ide-launch-123");
  assert.equal(result.ide, "cursor");

  assert.equal(srv.requests.length, 1);
  const req = srv.requests[0];
  assert.equal(req.method, "POST");
  assert.equal(req.url, LAUNCH_PATH);
  assert.equal(req.headers.authorization, "Bearer gck_testkey0000000000000000000000");
  assert.match(String(req.headers["content-type"]), /application\/json/);

  const sentBody = JSON.parse(req.body);
  assert.deepEqual(sentBody, {
    message: "Refactor the auth module, add tests",
    selected_repository: "me/app",
    branch_suffix: "remote-autopilot",
    ide: "cursor",
  });
  // The server forces origin itself (extra="forbid") — we must never send it.
  assert.ok(!("origin" in sentBody), "origin must not be sent (server-forced)");
  assert.ok(!("prd_markdown" in sentBody), "no PRD given → no prd_markdown");
});

test("launch base64-encodes a raw PRD and omits message on the prd path", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(202, { "content-type": "application/json" });
    res.end(JSON.stringify({ loop_id: "loop-prd", project_id: "ide-launch-9" }));
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const prd = "# My PRD\n\n- [ ] do the thing\n";
  const result = await launch({ prdMarkdown: prd, prdFilename: "my-prd.md" }, { ...home, env: bareEnv() });

  assert.equal(result.ok, true);
  const sentBody = JSON.parse(srv.requests[0].body);
  assert.equal(sentBody.prd_markdown, Buffer.from(prd, "utf8").toString("base64"));
  assert.equal(sentBody.prd_filename, "my-prd.md");
  assert.ok(!("message" in sentBody));
  // No IDE signal in env → fallback label is sent.
  assert.equal(sentBody.ide, IDE_LABEL_FALLBACK);
  assert.equal(result.ide, IDE_LABEL_FALLBACK);
});

test("launch fails cleanly (ok:false) when no credentials are paired", async () => {
  const home = await tempHome();
  const result = await launch({ message: "build X" }, { ...home });
  assert.equal(result.ok, false);
  assert.match(result.error ?? "", /not paired/);

  const log = await fs.readFile(notifyLogPath(home), "utf8");
  assert.match(log, /LAUNCH FAIL: not paired/);
});

test("launch reports a non-2xx with the server detail and the status code", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(403, { "content-type": "application/json" });
    res.end(JSON.stringify({ detail: "ralph:start permission required" }));
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const result = await launch({ message: "build X" }, { ...home, env: bareEnv() });
  assert.equal(result.ok, false);
  assert.equal(result.status, 403);
  assert.match(result.error ?? "", /403/);
  assert.match(result.error ?? "", /permission required/);
});

test("launch is non-blocking on a network/timeout error (server never responds)", async (t) => {
  const home = await tempHome();
  const srv = await mockServer(() => {
    /* intentionally no res.end() → forces a timeout */
  });
  t.after(() => srv.close());
  await pair(home, srv.url);

  const result = await launch({ message: "build X" }, { ...home, env: bareEnv(), timeoutMs: 100 });
  assert.equal(result.ok, false);
  assert.match(result.error ?? "", /timeout after 100ms/);

  const log = await fs.readFile(notifyLogPath(home), "utf8");
  assert.match(log, /LAUNCH FAIL: timeout/);
});

test("launch rejects neither/both of message and prd before any network call", async () => {
  const home = await tempHome();
  // Neither.
  const neither = await launch({}, { ...home, env: bareEnv() });
  assert.equal(neither.ok, false);
  assert.match(neither.error ?? "", /task message or PRD is required/);
  // Both.
  const both = await launch(
    { message: "x", prdMarkdown: "# p\n- [ ] y\n" },
    { ...home, env: bareEnv() },
  );
  assert.equal(both.ok, false);
  assert.match(both.error ?? "", /not both/);
});

test("explicit server option overrides the credentials server", async (t) => {
  const home = await tempHome();
  const srv = await mockServer((_req, res) => {
    res.writeHead(202, { "content-type": "application/json" });
    res.end(JSON.stringify({ loop_id: "loop-1" }));
  });
  t.after(() => srv.close());
  // Pair against a bogus server, then override with the live one.
  await pair(home, "https://unused.invalid");

  const result = await launch({ message: "build X" }, { ...home, env: bareEnv(), server: srv.url });
  assert.equal(result.ok, true);
  assert.equal(srv.requests.length, 1);
});
