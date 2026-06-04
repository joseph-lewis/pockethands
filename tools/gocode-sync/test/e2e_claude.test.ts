// End-to-end integration test for the CLAUDE sync path — specifically the
// real-world hook-plumbing bug found 2026-06-04 by driving an actual Claude
// Code session on a Mac.
//
// THE BUG: the installed Claude `Stop` hook is
//   npx -y @trygocode/sync on-sync --source claude_code --session "$CLAUDE_SESSION_ID" --stdin
// Claude Code does NOT export $CLAUDE_SESSION_ID (it delivers session data on
// stdin instead), so the flag expands to the EMPTY STRING:  --session ""
// The CLI used to coalesce `asString(flags.session) ?? stdinSession`, but `??`
// only falls through on null/undefined — NOT "" — so the empty flag CLOBBERED
// the valid `session_id` from stdin, leaving no session → captureClaude found no
// transcript → "nothing to sync" on EVERY real Claude turn.
//
// This test reproduces the exact real payload (session_id + transcript_path on
// stdin, empty --session flag) and asserts the upload still happens. It runs the
// BUILT CLI as a subprocess against a local mock GoCode server — the same harness
// idiom as e2e_opencode.test.ts.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
// dist/test/e2e_claude.test.js -> dist/src/cli.js
const CLI = path.resolve(__dirname, "..", "src", "cli.js");

interface MockServer {
  url: string;
  uploads: Array<{ auth?: string; body: any }>;
  gateEnabled: { value: boolean };
  close: () => Promise<void>;
}

async function startMockServer(): Promise<MockServer> {
  const uploads: Array<{ auth?: string; body: any }> = [];
  const gateEnabled = { value: true };
  const server = http.createServer((req, res) => {
    const { method, url } = req;
    if (method === "GET" && url === "/api/v1/ide-chats/settings") {
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ enabled: gateEnabled.value }));
      return;
    }
    if (method === "POST" && url === "/api/v1/ide-chats/upload") {
      const chunks: Buffer[] = [];
      req.on("data", (c) => chunks.push(c as Buffer));
      req.on("end", () => {
        let body: any = null;
        try {
          body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        } catch {
          /* record raw failure */
        }
        uploads.push({ auth: req.headers.authorization, body });
        res.writeHead(200, { "content-type": "application/json" });
        res.end(JSON.stringify({ ok: true, external_chat_id: body?.external_chat_id }));
      });
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const addr = server.address();
  const port = typeof addr === "object" && addr ? addr.port : 0;
  return {
    url: `http://127.0.0.1:${port}`,
    uploads,
    gateEnabled,
    close: () => new Promise<void>((resolve) => server.close(() => resolve())),
  };
}

async function tmpHomeWithCreds(server: string): Promise<string> {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gcsync-claude-e2e-"));
  await fs.mkdir(path.join(home, ".gocode"), { recursive: true });
  await fs.writeFile(
    path.join(home, ".gocode", "credentials"),
    JSON.stringify({ api_key: "gck_e2e", server, user_id: "github:42", label: "e2e" }),
  );
  return home;
}

function runCli(
  args: string[],
  stdin: string,
  env: NodeJS.ProcessEnv,
): Promise<{ code: number | null; stdout: string; stderr: string }> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [CLI, ...args], {
      env,
      stdio: ["pipe", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (d) => (stdout += d.toString()));
    child.stderr.on("data", (d) => (stderr += d.toString()));
    child.on("error", reject);
    child.on("close", (code) => resolve({ code, stdout, stderr }));
    child.stdin.end(stdin);
  });
}

/** Write a minimal real-shaped Claude JSONL transcript; return its path. */
async function writeClaudeTranscript(home: string, sessionId: string): Promise<string> {
  const dir = path.join(home, ".claude", "projects", "-work-demo");
  await fs.mkdir(dir, { recursive: true });
  const file = path.join(dir, `${sessionId}.jsonl`);
  const lines = [
    JSON.stringify({
      type: "user",
      message: { role: "user", content: "add a feature" },
      timestamp: "2026-06-04T13:00:00.000Z",
    }),
    JSON.stringify({
      type: "assistant",
      message: { role: "assistant", content: [{ type: "text", text: "# Done\n\nAdded it." }] },
      timestamp: "2026-06-04T13:00:05.000Z",
    }),
  ];
  await fs.writeFile(file, lines.join("\n") + "\n");
  return file;
}

test(
  "e2e REGRESSION: Claude hook with EMPTY --session falls back to stdin session_id → upload",
  async () => {
    const mock = await startMockServer();
    const home = await tmpHomeWithCreds(mock.url);
    const sessionId = "1d2c6a9d-1ccf-49f2-8168-e4d24ce549c8";
    try {
      const transcriptPath = await writeClaudeTranscript(home, sessionId);
      // EXACT real Claude Stop-hook stdin payload.
      const stdin = JSON.stringify({
        session_id: sessionId,
        transcript_path: transcriptPath,
        cwd: "/work/demo",
        hook_event_name: "Stop",
      });

      // EXACT real hook argv: --session "" (because $CLAUDE_SESSION_ID is unset).
      const res = await runCli(
        ["on-sync", "--source", "claude_code", "--session", "", "--stdin", "--verbose"],
        stdin,
        { ...process.env, HOME: home, CLAUDE_SESSION_ID: "" },
      );

      assert.equal(res.code, 0, `cli exited ${res.code}; stderr=${res.stderr}`);
      assert.equal(
        mock.uploads.length,
        1,
        `expected exactly one upload; got ${mock.uploads.length}. stdout=${res.stdout} stderr=${res.stderr}`,
      );
      const body = mock.uploads[0].body;
      assert.equal(body.source, "claude_code");
      assert.ok(Array.isArray(body.messages) && body.messages.length === 2, "both messages captured");
      // Markdown content preserved verbatim.
      assert.ok(
        body.messages.some((m: any) => typeof m.content === "string" && m.content.includes("# Done")),
        "assistant markdown captured verbatim",
      );
    } finally {
      await mock.close();
      await fs.rm(home, { recursive: true, force: true });
    }
  },
);

test(
  "e2e: Claude session id can be DERIVED from transcript_path when both session inputs are empty",
  async () => {
    const mock = await startMockServer();
    const home = await tmpHomeWithCreds(mock.url);
    const sessionId = "aaaa1111-bbbb-2222-cccc-333344445555";
    try {
      const transcriptPath = await writeClaudeTranscript(home, sessionId);
      // Pathological payload: session_id MISSING, only transcript_path present.
      const stdin = JSON.stringify({
        transcript_path: transcriptPath,
        hook_event_name: "Stop",
      });
      const res = await runCli(
        ["on-sync", "--source", "claude_code", "--session", "", "--stdin", "--verbose"],
        stdin,
        { ...process.env, HOME: home, CLAUDE_SESSION_ID: "" },
      );
      assert.equal(res.code, 0, `cli exited ${res.code}; stderr=${res.stderr}`);
      assert.equal(mock.uploads.length, 1, "derived session id from transcript filename → upload");
    } finally {
      await mock.close();
      await fs.rm(home, { recursive: true, force: true });
    }
  },
);
