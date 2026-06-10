import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { captureClaude, encodeProjectDir, claudeSessionFile } from "../src/capture/claude.js";
import { captureCursor } from "../src/capture/cursor.js";
import { captureOpenCode } from "../src/capture/opencode.js";

async function tmpHome(): Promise<string> {
  return fs.mkdtemp(path.join(os.tmpdir(), "gcsync-"));
}

test("encodeProjectDir replaces / and . with -", () => {
  assert.equal(encodeProjectDir("/Users/me/proj.v2"), "-Users-me-proj-v2");
});

test("claudeSessionFile prefers explicit transcriptPath", () => {
  const p = claudeSessionFile({ sessionId: "s", cwd: "/c", transcriptPath: "/explicit/path.jsonl" });
  assert.equal(p, "/explicit/path.jsonl");
});

test("captureClaude reads ONLY the current session file", async () => {
  const home = await tmpHome();
  const cwd = "/work/proj";
  const dir = path.join(home, ".claude", "projects", encodeProjectDir(cwd));
  await fs.mkdir(dir, { recursive: true });
  // current session
  const lines = [
    JSON.stringify({ type: "user", message: { role: "user", content: "Hello world" }, timestamp: "2026-01-01T00:00:00Z" }),
    JSON.stringify({ type: "assistant", message: { role: "assistant", content: [{ type: "text", text: "Hi back" }] } }),
    JSON.stringify({ type: "system", message: { role: "system", content: "ignore me" } }),
  ].join("\n");
  await fs.writeFile(path.join(dir, "sess-1.jsonl"), lines);
  // a DIFFERENT session that must NOT be read
  await fs.writeFile(path.join(dir, "sess-2.jsonl"), JSON.stringify({ type: "user", message: { role: "user", content: "OTHER CHAT" } }));

  const res = await captureClaude({ sessionId: "sess-1", cwd }, { home });
  assert.ok(res);
  assert.equal(res!.source, "claude_code");
  assert.equal(res!.ide_session_id, "sess-1");
  assert.equal(res!.messages.length, 2); // system skipped
  assert.equal(res!.messages[0].content, "Hello world");
  assert.equal(res!.messages[1].content, "Hi back");
  assert.equal(res!.title, "Hello world");
  // No message from the other chat leaked in.
  assert.ok(!res!.messages.some((m) => m.content.includes("OTHER CHAT")));
});

test("captureClaude returns null when the session file is missing", async () => {
  const home = await tmpHome();
  const res = await captureClaude({ sessionId: "nope", cwd: "/x" }, { home });
  assert.equal(res, null);
});

test("captureCursor reads from the hook payload (legacy inline shape)", async () => {
  const ok = await captureCursor({
    conversation_id: "conv-9",
    workspace_path: "/work/repo",
    title: "My chat",
    messages: [
      { role: "user", content: "do a thing" },
      { role: "assistant", content: [{ text: "done" }] },
    ],
  });
  assert.ok(ok);
  assert.equal(ok!.source, "cursor");
  assert.equal(ok!.ide_session_id, "conv-9");
  assert.equal(ok!.messages.length, 2);
  assert.equal(ok!.title, "My chat");

  // No id AND no transcript_path → cannot key a stable chat → null (fail-safe).
  assert.equal(await captureCursor({ messages: [{ role: "user", content: "x" }] }), null);
  // No messages → null.
  assert.equal(await captureCursor({ conversation_id: "c" }), null);
});

test("captureCursor reads a Cursor 3.x transcript_path JSONL file", async () => {
  // Cursor 3.x stop-hook payload carries a transcript_path (no inline messages).
  // Each JSONL line: { role, message: { content: [ {type:"text",text} ] } }.
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "cursor-tx-"));
  const file = path.join(dir, "abc-123-def.jsonl");
  const lines = [
    JSON.stringify({ role: "user", message: { content: [{ type: "text", text: "hello from cursor 3.x" }] } }),
    JSON.stringify({ role: "assistant", message: { content: [
      { type: "text", text: "hi there" },
      { type: "tool_use", name: "Shell" },
    ] } }),
    "", // blank line tolerated
    "not json — skipped",
  ].join("\n");
  await fs.writeFile(file, lines, "utf8");

  const res = await captureCursor({
    transcript_path: file,
    workspace_path: "/work/repo",
  });
  assert.ok(res, "should capture from transcript_path");
  assert.equal(res!.source, "cursor");
  // Session id derived from the filename when no explicit conversation_id.
  assert.equal(res!.ide_session_id, "abc-123-def");
  assert.equal(res!.messages.length, 2);
  assert.equal(res!.messages[0].role, "user");
  assert.equal(res!.messages[0].content, "hello from cursor 3.x");
  assert.equal(res!.messages[1].role, "assistant");
  assert.ok(res!.messages[1].content.includes("hi there"));
  assert.ok(res!.messages[1].content.includes("[tool: Shell]"));

  // Missing transcript file → null (fail-safe, never throws).
  assert.equal(
    await captureCursor({ transcript_path: path.join(dir, "nope.jsonl") }),
    null,
  );
});

test("captureCursor SUPPRESSES Ralph/Homer loop-iteration transcripts", async () => {
  // A loop iteration's transcript carries the loop-body sentinel markers the
  // runner injects (RALPH_ITER_OK / RALPH_ALL_DONE / HOMER_QUESTION …). These must
  // NOT become synced chats.
  const loop = await captureCursor({
    conversation_id: "loop-iter-1",
    messages: [
      { role: "user", content: "...emit RALPH_ITER_OK when the iteration succeeds, RALPH_ALL_DONE when the tracker is complete..." },
      { role: "assistant", content: "Done. RALPH_ITER_OK" },
    ],
  });
  assert.equal(loop, null, "loop-origin transcript must be suppressed");

  // Homer marker variant is also suppressed.
  const homer = await captureCursor({
    conversation_id: "loop-iter-2",
    messages: [
      { role: "user", content: "If you need clarification emit HOMER_QUESTION on its own line." },
    ],
  });
  assert.equal(homer, null, "homer loop-origin transcript must be suppressed");

  // A normal human chat that merely mentions the word "ralph" is NOT suppressed.
  const human = await captureCursor({
    conversation_id: "human-1",
    messages: [
      { role: "user", content: "can you help me name a variable ralph_count?" },
      { role: "assistant", content: "Sure." },
    ],
  });
  assert.ok(human, "normal chat must NOT be suppressed (no false positive)");
  assert.equal(human!.messages.length, 2);

  // Escape hatch: env override disables suppression.
  process.env.GOCODE_SYNC_NO_LOOP_SUPPRESS = "1";
  const notSuppressed = await captureCursor({
    conversation_id: "loop-iter-3",
    messages: [{ role: "user", content: "emit RALPH_ALL_DONE" }],
  });
  delete process.env.GOCODE_SYNC_NO_LOOP_SUPPRESS;
  assert.ok(notSuppressed, "override must disable suppression");
});

test("captureOpenCode parses the SDK { info, parts } shape (current session only)", async () => {
  const res = await captureOpenCode({
    session_id: "ses_abc",
    workspace_path: "/work/repo",
    title: "My OpenCode chat",
    messages: [
      {
        info: { id: "m1", role: "user", time: { created: 1735689600000 } },
        parts: [{ type: "text", text: "build the feature" }],
      },
      {
        info: { id: "m2", role: "assistant" },
        parts: [
          { type: "reasoning", text: "secret thinking" },
          { type: "tool", tool: "edit" },
          { type: "text", text: "done — shipped it" },
        ],
      },
    ],
  });
  assert.ok(res);
  assert.equal(res!.source, "opencode");
  assert.equal(res!.ide_session_id, "ses_abc");
  assert.equal(res!.workspace_path, "/work/repo");
  assert.equal(res!.title, "My OpenCode chat");
  assert.equal(res!.messages.length, 2);
  assert.equal(res!.messages[0].role, "user");
  assert.equal(res!.messages[0].content, "build the feature");
  // epoch-ms `time.created` → ISO timestamp
  assert.equal(res!.messages[0].ts, "2025-01-01T00:00:00.000Z");
  // assistant: visible text + tool summary are synced; reasoning is NOT (privacy)
  assert.match(res!.messages[1].content, /\[tool: edit\]/);
  assert.match(res!.messages[1].content, /done — shipped it/);
  assert.doesNotMatch(res!.messages[1].content, /secret thinking/);
});

test("captureOpenCode accepts sessionID alias + a {data:[...]} wrapper", async () => {
  const res = await captureOpenCode({
    sessionID: "ses_xyz",
    directory: "/repo",
    messages: { data: [{ info: { role: "user" }, parts: [{ type: "text", text: "hi" }] }] },
  } as never);
  assert.ok(res);
  assert.equal(res!.ide_session_id, "ses_xyz");
  assert.equal(res!.workspace_path, "/repo");
  assert.equal(res!.messages.length, 1);
  assert.equal(res!.messages[0].content, "hi");
});

test("captureOpenCode tolerates a lenient string-content fallback", async () => {
  const res = await captureOpenCode({
    session_id: "ses_str",
    workspace_path: "/r",
    messages: [{ role: "assistant", content: "plain string content" }],
  });
  assert.ok(res);
  assert.equal(res!.messages.length, 1);
  assert.equal(res!.messages[0].content, "plain string content");
});

test("captureOpenCode is fail-safe: no id or no messages → null", async () => {
  // No session id → cannot key a stable chat.
  assert.equal(
    await captureOpenCode({ messages: [{ info: { role: "user" }, parts: [{ type: "text", text: "x" }] }] }),
    null,
  );
  // Stable id but no usable messages.
  assert.equal(await captureOpenCode({ session_id: "ses_empty", messages: [] }), null);
  // Parts of an unrecognised type carry no text → message dropped → null.
  assert.equal(
    await captureOpenCode({ session_id: "ses_misc", messages: [{ info: { role: "assistant" }, parts: [{ type: "file", url: "x" }] }] }),
    null,
  );
});
